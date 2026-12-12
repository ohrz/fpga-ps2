# KNOWLEDGE – rules and problems

Status: 2026-11-21

## 1. Base system in the repository

- **K1 Board files and constraints.** The vivado flow copies `firmware/targets/<p>/board_files` and `constraints`
  with `cp -r` into `firmware/build/<p>/`. The project scripts find them there through `$origin_dir/../../`.
  - A directory in `VIVADO_IP_DIRS` goes into `hw/` (one level more). Use a real directory there, not a link.

- **K2 lab.local.mk.** `firmware/common/lab.mk` includes `../../lab.local.mk` relative to its own path.
  Thus put `lab.local.mk` into the root of the repository. The file is not in Git.

- **K3 PLATFORM_FLOWS.** `common.mk` reads `PLATFORM_FLOWS` with `sed` from the text of the board profile.
  An `include` does not supply it. Thus `platform.mk` contains the line itself, and `platform-base.mk` does not.

- **K4 Self-check.** `make test` uses `firmware/recomp/scripts/selfcheck.sh`. It examines the flows of the base
  system and the flows of fpga-ps2 for the ZCU106.

- **K8 Extensions.** `firmware/recomp/mk/<flow>.mk` has an effect only through the dispatcher.
  A direct call of `make -f Makefiles/kernel/Makefile build` builds a kernel without the fragments of fpga-ps2.
  `make test` makes sure that the dispatcher merges each file of `RECOMP_KERNEL_FRAGMENTS`.

## 2. Network boot

- **K5 NFS export file.** `FLOW=boot make tftpboot` of the base system writes `/etc/exports.d/base-<p>.exports`.
  This export does not have the settings of fpga-ps2. Use `FLOW=netboot make tftpboot`.
  It writes `fpga-ps2-<p>.exports`.

- **K6 HDMI installer.** `install-hdmi-bundle.sh` of the base system needs a boot directory with `BOOT.bin` and a
  `uEnv.txt` with the HDMI entry. `FLOW=boot make copy` makes this directory in `firmware/build/`.
  The card does not get this `BOOT.bin`.

- **K7 SD card.** The rootfs flow adds the `/mnt/boot` line to `fstab` only with `FLOW=rootfs make write`.
  Thus the NFS root does not mount the SD card. U-Boot writes `bootmenu-last.txt` on the card when the
  menu entry changes ("last entry" in `files/uEnv.txt`).

- **K9 Kernel in the NFS root.** A kernel build with changed options keeps the kernel release
  (`6.12.0-g7e47ae4ab22e-dirty`). `FLOW=rootfs make build` does not run again for an existing root file system.
  Thus run `FLOW=netboot make install` after each kernel build. It puts the new modules into the NFS root.

- **K17 dpkg-deb -x and the merged /usr.** On Ubuntu 24.04, `/lib`, `/bin` and `/sbin` are links into `/usr`.
  `dpkg-deb -x <deb> <root>` replaces the link `<root>/lib` with a directory when the package has files in `./lib/`
  (the kernel package has `./lib/modules`). Then `<root>/lib/ld-linux-aarch64.so.1` is missing and no program starts.
  The first `FLOW=netboot make install` did this to the NFS root (found 2026-11-07, the board did not boot it).
  - Use `dpkg-deb --fsys-tarfile <deb> | tar -x --keep-directory-symlink -C <root>`. `install` now does this and
    repairs a root file system with a `/lib` directory (proposal F4 for the base system).

- **K26 Hardware test of the boot menu entry** (2026-11-07, then entry 8 of a shared card, now entry 3). Board reset,
  then two boots: U-Boot commands in RAM, then the boot menu entry. U-Boot loads `zcu106_hdmi.bit.bin` (`fpga load`), `Image` and `system-zcu106-hdmi.dtb` over TFTP.
  Linux boots over NFS to the login. Loaded: `xilinx_hdmi_tx`, `xilinx_hdmi_rx`, `xilinx_vphy`, `dp159`, `lima`.
  - `card2-HDMI-A-1` is `connected`. The HDMI capture shows tty1 at 1280x720, 29.99 Hz.
  - Note: at the U-Boot prompt, the variables of the card are not set. `load mmc 0:1 ${scriptaddr} uEnv.txt` and
    `env import -t ${scriptaddr} ${filesize}` set them without a write to the card. Do not run `remember` by hand,
    it writes `bootmenu-last.txt`.

- **K74 TFTP files without sudo** (2026-11-08 14:00). The user owns `/srv/tftp/recomp-zcu106` (one time:
  `sudo chown -R $USER: /srv/tftp/recomp-zcu106`). `PLATFORM=zcu106 FLOW=netboot RECOMP_DESIGN=zcu106_hdmi_gs
  make tftp-copy` copies the kernel, the base DTB, the bitstream and the DTB of the design without sudo. It prints the
  md5 sums.
  - It uses sudo only if the directory is not writable. `make tftpboot` still needs sudo for the NFS export.
    First run 14:00: PASS, bitstream md5 7812662705c41c16a2cead68bc7b74f9.

- **K80 Bitstream 5 with M6f on the board** (2026-11-08 14:53 to 15:05, approval of the user).
  - Boot: the autoboot ran entry 7 (MiSTer). The manual entry 8 at the prompt did not write `bootmenu-last.txt`,
    because `fatwrite` needs `devtype`, `devnum` and `distro_bootpart` of the distro boot. The next boot must set them.

- **K112 Boot menu of the ZCU106** (2026-11-11). Do not press a key at "Hit any key to stop autoboot". The U-Boot default
  environment has no menu entries. `boot.scr` imports `uEnv.txt` and shows the boot menu. If the prompt `ZynqMP>` is
  there, type `boot`.

## 3. Display: Mali-400 and the HDMI output

- **K10 Lima.** The GPU node of `zynqmp.dtsi` (linux-xlnx `xilinx-v2025.2`) has the interrupt names and clock names
  of the lima driver. All six interrupts are SPI 132. Lima requests them with `IRQF_SHARED`.
  `xilinx_defconfig` does not set `CONFIG_DRM_LIMA`. fpga-ps2 sets it as module (`kernel-recomp.config`).

- **K11 Display.** Lima only renders. It has no display output. Mesa of Ubuntu 24.04 has `lima_dri.so` and
  `zynqmp-dpsub_dri.so` (DisplayPort of the PS). The HDMI output of `zcu106_hdmi` uses the DRM driver `xlnx`
  (`xlnx-pl-disp`).
  - Mesa has no `xlnx` entry. Thus HDMI output of a lima image needs a buffer export from the
    render node to the `xlnx` device (not tested).

- **K55 GS picture to the HDMI output** (2026-11-07, study by reading the base system, adapter in GHDL). The HDMI design of
  the ZCU106 is in `firmware/targets/zcu106/scripts/2025.2/zcu106_hdmi.tcl`. It has this chain:
  `v_frmbuf_rd` (DDR through `S_AXI_HP1_FPD`, 300 MHz, lines 768-785 and 872) to `v_hdmi_tx_ss` (line 873) to the Video
  PHY. The design has no mixer and no scaler. Linux drives it with `xlnx-pl-disp`, the plane format is XRGB8888
  (`dts/zcu106-hdmi-user.dtsi` line 67). Only HP0 and HP1 are enabled (line 583).
  - Option A (chosen): the GS writes each frame into a DDR frame buffer, and Linux shows it on the DRM plane. The HDMI
    chain stays as it is. The GS needs its own AXI port (HP2 or HP3) and a DDR region (proposal F6).
  - `gs_fbout.vhd` takes the pixel stream of `gs_pcrtc` and writes XRGB8888 rows with AXI4 INCR bursts. The picture is
    in the centre of the buffer, with a repeat of 1 or 2 in each direction. It has a double buffer, `o_front` and
    `o_frame_done` after all B responses. A line buffer of `LINES` rows takes up the AXI latency. A size error or a
    B error drops the frame (`o_frame_drop`), and the front buffer does not change.
  - Stall (2026-11-08): the output `o_ready` (flip-flop, generic `STALL_EN`, default true) stalls `gs_pcrtc`. The unit
    takes a pixel only if `i_valid` and `o_ready` are high at the same clock. `o_ready` goes low before the first
    pixel of a row when `LINES` rows are not written yet. With `STALL_EN` false, a full line buffer drops the frame.
  - Burst path (2026-11-08): the address channel gives one burst address in each clock. Each burst has its beats and a
    flag for the last burst of the row. A queue of `AW_AHEAD` entries carries each burst from the address register to
    the data channel.
    The data channel does not wait for the AW handshake. It has no idle clock between two bursts and between two rows.
    Vivado OOC: 664 LUT, 335 FF, 8 BRAM, WNS +0.540 ns at 4.0 ns.
  - Limits: with a repeat of 2x2 the write rate is the peak of the port. The stall holds `gs_pcrtc`, thus no frame
    drops.
  - Scratch testbench (640 x 256, 2x2): the values give the frame time as a multiple of the pixel clocks. A slave that
    accepts the address in advance gives 1.000 (before the burst path: 1.040). The model `axi_mem_model` gives 1.219
    (before: 1.279), because it accepts one address at a time and has 3 idle clocks between two bursts. A row of 1 pixel
    needs 1 clock with the ideal slave and `LINES` 8, and 4.9 clocks with the model (before: 5.8). These two numbers are
    from before the W/AW change (not measured again).
  - A row stays 4 clocks in the line buffer (from the code), thus the unit gives
    `LINES` / 4 rows in each clock at most. The adapter has one clock. The border is not cleared. Not proven: the mapping of XR24 to the format of `v_frmbuf_rd`, the 720p
    mode of the capture, the DDR latency.
  - AXI4 W before AW (2026-11-08): AXI4 (A3.3.1) says that a master must not wait for AWREADY before it asserts
    WVALID. The old `gs_fbout` put a burst into its burst queue only at the AW handshake. The old `gs_mem` sent
    the W beats of a write-back only after the AW handshake (state `W_AW`). A slave or an interconnect that waits
    for WVALID before AWREADY stopped both units (deadlock).
  - Now `gs_fbout` puts the burst into the queue when it
    loads the address register. The data channel can lead the address channel by one burst at most. `gs_mem` starts
    AW and W of a write-back at the same clock (states `W_IDLE`, `W_W`, `W_B`). A W beat waits only for the copy
    into the victim buffer.
  - `axi_mem_model` has the generic `W_BEFORE_AW` (default false, the old behavior). With true, the model gives
    AWREADY only after WVALID of the burst. In about half of the bursts it accepts all beats before the address.
    With true, the old units stop in each run (TIMEOUT). The new units PASS: `gs_fbout_tb` configurations 17 to 19,
    `gs_mem_tb` seeds 4 and 5.
  - Vivado OOC at 4.0 ns: `gs_fbout` has WNS +0.540 ns (664 LUT, 335 FF, 8 BRAM). `gs_mem` has WNS +0.512 ns (4506 LUT,
    1837 FF, 16 BRAM). The old units in the same session: WNS +0.553 and +0.454 ns. The critical paths are not in the
    changed logic (`w_line` to `ready_r`, `lk_way` to `s1_wdata`). Mutations: `gs_fbout` 87 of 87 KILLED,
    `gs_mem` 76 of 76 KILLED. Simulation only, not proven on hardware.

- **K59 Display chain in GHDL** (2026-11-08, `gs_disp_chain_tb`). `gs_pcrtc` (`MEM_VAR`) reads through client 0 of
  `gs_memarb` from `gs_mem` and the AXI model. Its pixels go through `gs_fbout` to a frame buffer slave. A host
  client writes the memory image of each frame and starts a flush, or the testbench loads the model directly. Random
  traffic clients read and write in parallel. The frame buffer is compared with the pixels of the CPU GS.
  - Mutations: a tag swap in `gs_memarb`, `gs_pcrtc` on the wrong client, a stride error of `gs_fbout` and a missing
    flush give FAIL. The missing flush shows only in a compare of the DDR model: the display reads through the same
    cache. A small `FIFO_DEPTH` of `gs_pcrtc` gives the same pixels, only slower.
  - `axi_mem_model.vhd` keeps its memory in one shared variable: two instances use the same array. Thus the frame
    buffer has its own slave in the testbench. The model also starts with integer'left, not 0.
  - No combinational loop between `o_ready` of `gs_memarb` and the valid of `gs_pcrtc`.
  - Cause: with the model `axi_mem_model`, `gs_fbout` needs 4.9 clocks for a row of 1 pixel (burst path, before: 5.8).
    The numbers of this bullet are from the version before the burst path. A row of 1 pixel is one burst of one beat, and no burst can hold two
    rows. A cache line of `gs_mem` holds 8 rows of one column, thus after a miss `gs_pcrtc` gives 8 rows in 8 clocks.
    One clump fills 7 of the 8 rows of the line buffer (`LINES`), also with a fast AXI side.
  - Rule in `gs_disp_chain_tb`: `DROP_MAX_W` (4) is the widest picture with an accepted drop. A drop is correct only if
    these conditions are true. The line buffer was full, and one `o_frame_drop` came without `o_frame_done`. `o_front`
    and `o_frame_cnt` did not change, and `o_drop_cnt` counted it. The front buffer keeps the last complete picture.
  - Configuration 4 (`LINES` 3, frames 150 to 200) forces 3 or 4 drops. 5 mutations of the drop report give FAIL.
  - Stall (2026-11-08): `o_ready` of `gs_fbout` drives `i_ready` of `gs_pcrtc`. The stall costs no margin, because
    `gs_pcrtc` holds the pixel and its flags. The testbench checks this hold. `DROP_MAX_W` is 0 by default.

- **K69 Live display of the FPGA GS without a copy** (2026-11-08 12:50, ZCU106, bitstream 3, approval of the user).
  - The copy of `gs_drmshow` gives about 5 pictures in each second (124 copies in 25 s, 32-bit loads from device
    memory). It has no sync with the display.
  - Live buffers (`gs_drm_live`): one DRM dumb buffer of 1280 x 1440 (pitch 5120) holds the two GS buffers. Two frame buffers
    (ADDFB2, offsets 0 and 0x384000) point into it. The physical address comes from
    `/sys/kernel/debug/dri/2/framebuffer` (line `dma_addr=`), here 0x60600000 in the CMA area below 2 GB. Thus the GS
    masters reach it. `gsfpga_play --fb 0x60600000` sets FB_BASE0 and FB_BASE1, and `gs_fbout` writes into the buffers.
  - `CONFIG_STRICT_DEVMEM` is off in the kernel, thus `gsfpga_play` can map the CMA memory through `/dev/mem`.
  - The program flips the CRTC (`DRM_IOCTL_MODE_PAGE_FLIP` with event) at each change of `FB_STATUS` FRONT. The CRTC
    offset (`SETCRTC` x, y) puts the center of the 1280 x 720 buffer at the center of the mode.
  - Tearing (user, 12:57, the blue square in the lower part): the first version had no sync between the GS and the
    display. That version was `gs_drmshow --live`, with a flip at each change of FRONT. `gs_fbout` writes the back buffer for 3.55 ms after
    each GS vsync (FB_STATUS BUSY 16.5 % of the time, 150 frames in 3 s). A flip occurs at the next HDMI vblank. When
    the vblank comes later than the start of the next GS frame, the GS writes the buffer that the display still reads.
    The GS rate (49.92 Hz) and the HDMI rate (50.00 Hz) are not locked, thus this occurs again and again.
  - Fix (13:01): `gsfpga_play --drm-live` (`gs_drm.c`, hooks `vsync_wait` and `frame_done` of `gsplay_env_t`). The
    frame done callback asks for the flip. At the next VSYNC record the replay waits for the flip event. Only then the
    next frame starts. Thus the GS writes only the buffer that is not on the display. The replay runs at the rate of the
    HDMI output.
  - PASS: gskit-basic 600 frames, 600 flips, 600 flip waits, 1 vblank wait (start), 0 errors, 0 drops.
    The capture clip shows no split square (visual check, the capture has 30 frames in each second). `gs_drmshow
    --live` is removed, `gs_drmshow` keeps the copy and the color bars.
  - No DMA unit and no PL-DDR are necessary for this path. The GS writes to the PS-DDR, and `v_frmbuf_rd` of the HDMI
    design reads it. PS-DDR only, PL-DDR later if necessary (user, 2026-11-08).

- **K84 GoW2 time for each frame on the board: GS and CPU** (2026-11-08 15:55 to 16:20, bitstream 5, title menu).
  - `gs_drm_wait` stopped at EINTR of `poll()`, thus each signal gave "DRM wait for the flip: no event". Fix: wait again
    for the remaining time (`gs_drm.c`). Compiled, board NOT RUN.

## 4. ZCU106 hardware

- **K12 DDR after a warm start** (from [fpga-mister](https://github.com/ohrz/fpga-mister), 2026-11-07, cause not known). After many PL design changes, data in
  the DDR at `0x3800_0000` had the same error pattern at each load. Then U-Boot stopped with a Synchronous Abort during
  a TFTP load. A hard reset of the board (JTAG or power) and a second boot removed the problem.
  If the DDR data is wrong after a warm start, do a hard reset.

- **K24 XSA of zcu106_hdmi.** The export script of the base system uses `write_hw_platform -include_bit -hw` by default.
  For `zcu106_hdmi`, Vivado stops with `platform.name needs to be set before generating a XSA`.
  The board profile of fpga-ps2 sets `VIVADO_XSA_EXPORT_ARGS := --fixed` (`write_hw_platform -fixed`).
  `build-hdmi-dtb.sh` needs only this XSA. It also needs the clone `_Checkouts/device-tree-xlnx`
  (`VIVADO_VER=2025.2 firmware/common/scripts/checkout.sh device-tree-xlnx`).

- **K66 Device tree of zcu106_hdmi_gs** (2026-11-08, PLAN M5ak). Offline checks only, not booted.
  - The HDMI nodes of `zcu106_hdmi_gs` are the same as in `zcu106_hdmi`. Thus no new DTB comes from the XSA.
    `firmware/recomp/scripts/build-gs-dtb.sh` applies `firmware/recomp/dts/zcu106-hdmi-gs.dtso` to
    `system-zcu106-hdmi.dtb` with `fdtoverlay`. The result is `firmware/build/zcu106/2025.2/hdmi_gs/system-zcu106-hdmi-gs.dtb`.
  - The base DTB has `__symbols__` (`dtc -@`), thus the overlay uses the labels `amba_pl` and `gic`.
  - `gs@b0000000` is `generic-uio` with a 64 KB window. `linux,uio-name` gives the UIO name `gs`.
  - The GS interrupt is `pl_ps_irq0` bit 6. Bits 0 to 5 have SPI 89 to 94 in `pl.dtsi`, thus the GS has SPI 95
    (GIC ID 127), level high.
  - The kernel binds `generic-uio` only with `uio_pdrv_genirq.of_id=generic-uio` (`linux_boot_args_uio` of the
    uEnv.txt). U-Boot replaces `/chosen/bootargs` of the DTB. Kernel: `CONFIG_UIO_PDRV_GENIRQ=m`, `CONFIG_STRICT_DEVMEM`
    is off, thus `/dev/mem` can map the registers and the reserved memory.
  - `gs-memory@70000000` reserves 32 MiB with `no-map`. Layout: GS memory 0x70000000 (4 MiB), GIF ring 0x70400000
    (1 MiB), frame buffers from 0x70800000. `gsfpga_play` puts frame buffer 1 directly after frame buffer 0
    (0x70B84000 at 1280 x 720).
  - dtc gives false `reg_format` warnings for an overlay. The script turns them off for the overlay and checks the
    merged DTB with all warnings (the same 6 warnings as the base DTB).

- **K71 `/dev/mem` of a `no-map` region is device memory on arm64** (2026-11-08, PLAN M6, O9).
  - `phys_mem_access_prot` (`arch/arm64/mm/mmu.c` lines 99 to 107, linux-xlnx of the kr260 build tree) gives
    Device-nGnRnE for each address outside the linear map, also without `O_SYNC`. The region `gs-memory` has `no-map`
    (K66). Thus `GSFPGA_MAP_CACHED` of `gsfpga.c` has no effect on this region.
  - Rules: use aligned accesses only (an unaligned access gives an alignment fault, see `devmem2` in K67). Read with
    aligned 64-bit loads. There is no write combining and no cache maintenance is necessary.
  - A DRM dumb buffer (CMA) is a different case. The live display (K69) writes it from the PL. The backend only gives
    its physical address to FB_BASE and never reads it.

## 5. FPGA design, synthesis and timing

- **K36 First picture of a dump from the VHDL chain** (2026-11-07). `gs_core.vhd` connects `gif_unpack`, a FIFO of 16
  register writes, `gs_vertex`, `gs_sprite` and `gs_addr`. It holds FRAME, SCISSOR, FBA, TEST and SCANMSK of the two
  contexts. `core_stimulus` takes the GIF records of the dump to frame 15. The testbench has a 4 MiB memory model.
  `core_picture` puts the memory into the CPU GS and makes the picture with the display registers of the dump.
  - graph, frame 15: 143 quadwords, 30 sprites, 402144 memory writes. The PPM is the same as the live PPM (`cmp`).
  - Memory ready at random 75 % of the clocks: PASS, the PPM is the same.
  - 3 of 4 mutations of the picture path give FAIL. The colour from vertex 0 is not found: both vertices have the same
    colour in this dump.
  - The alpha test of graph is ATE = 1, ATST NOTEQUAL, AREF 0. `gs_core` does it once for each sprite (flat colour).
  - `core_scan` shows that graph is the only sample that the chain can draw now. The other samples use triangles,
    points, TME, ABE, IMAGE transfers or a Z test with GEQUAL or GREATER.
  Not done: Z write, PATH1 and PATH2, FBA = 1, 16 and 24 bits in the chain, a GIF reset in the stream.

  Second step (2026-11-07): `gs_core` also draws triangles (`gs_tri`, strips and fans) and sends each pixel through
  `gs_blend`. A read port gets the destination pixel when the blend needs it. A FIFO of 16 results and a credit counter
  give the back pressure. The next primitive or register write waits until all pixels of the last primitive are
  written. New registers: ALPHA_1, ALPHA_2, COLCLAMP, PABE. `o_flags` (16 bits) shows the functions that the chain does
  not have.
  - The PPM is the same as the live PPM (`cmp`) for three dumps. These are graph frame 15, libgs-draw frame 15
    (5.36 million writes) and libgs-doublebuffer frames 15 and 60. This is also true with memory ready at random and
    read latencies 1 to 12.
  - libgs-doublebuffer sets flag 9 (a triangle box above 180 pixels, the integer edge of `gs_tri` can then differ from
    the float rule). The picture is the same, but this is not a proof for other large triangles.
  - The dumps use ALPHA 0x44 with alpha 0x80: the result does not use the destination. A mutation that sets the
    destination to 0 gives the same pictures. `core_random` makes a dump with random ALPHA, PABE, COLCLAMP, FBA,
    FBMSK, alpha test, XYOFFSET and PSMCT32, CT24, CT16, CT16S. It also makes the CPU GS picture of the dump. 80 random runs are the
    same as the CPU GS.
  - 13 mutations give a different picture or a testbench FAIL. The mutations change the blend select, the destination
    delay, the read address, the half-word select, the write lane and the meta address. The other mutations change
    the XYOFFSET of triangles, the triangle colour, the stall, the back pressure and the drain rule.
  - Run time in GHDL: libgs-draw 7 minutes, libgs-doublebuffer frame 15 6 minutes, frame 60 25 minutes.
  Third step (2026-11-07): `gs_pixel` (alpha test, DATE, Z test, blend) replaces `gs_blend`. The pixel sources are
  `gs_sprite`, `gs_tri`, `gs_tri_iip` (Gouraud colour or a Z gradient) and `gs_line` (points and lines). A second
  `gs_addr` makes the Z address (ZBUF_1, ZBUF_2). One read port gets the frame word and then the Z word when the
  primitive needs them. A pixel gives 0, 1 or 2 writes.
  - IDENTICAL to the live picture, all frame 15: graph, libgs-draw, libgs-doublebuffer and gskit-basic. gskit-basic
    has 224 triangles, 140 points and lines, a Z test and 42 Gouraud triangles (GHDL 30 minutes).
  - `core_random` has a FEATURES mask (1 Z, 2 Gouraud, 4 points and lines, 8 DATE) and writes the CPU GS memory too.
    A mutation of ZMSK changes only the Z buffer, thus the runs compare the picture and the memory. 26 random runs
    with Z, Gouraud, lines and DATE, read latencies 1 to 12: picture and memory the same as the CPU GS.
  - 8 mutations of the new paths give a different picture or memory. They change the Z compare, ZMSK, Z format,
    Gouraud colour, line pixel, Z read address, Z gradient and flat Z.
  - gskit-alpha: 52500 pixels differed, exactly the box of 26 Gouraud triangles of 150 x 350 pixels. With the exact
    big boxes of `gs_tri` and `gs_tri_iip` (K48a, K48b) gskit-alpha is IDENTICAL. Lines with a Z gradient set flag 3,
    `gs_line` has no Z.
  Fourth step (2026-11-08): IMAGE transfer host to local (`gs_xfer`) and texture (TME) on sprites and triangles with
  the nearest filter, all texture formats and CLUT.
  - IMAGE quadwords go through the FIFO of the register writes, thus the order stays. `gs_xfer` gets a quadword only
    when the pipeline is empty. Its writes go into a FIFO of 128 entries with priority at the write port. Other entries
    wait until `gs_xfer` is quiet for 7 clocks. 4-bit and 24-bit writes use the new output `o_mem_nmask`.
  - `gs_sprite_uv` gives the texture coordinate of a sprite pixel. The new unit `gs_tri_stq` gives S, T, Q or U, V of a
    triangle pixel with the float steps of `raster.cpp`. Its latency is 91 clocks with the fp32 units of K56. It is
    exact for a box up to 180 pixels.
  - `gs_texture` has a fixed memory latency. The core reads the texel word ahead with its own `gs_tex` and gives it 4
    clocks later. A second `gs_clut` gives the CLUT addresses. Pixel reads have priority at the read port. A tag FIFO
    routes the responses.
  - If the texture range can overlap the frame or Z buffer (`tex_overlap`), the core does one pixel at a time. Then
    each pixel needs about 37 clocks. Otherwise it does 1 to 2 clocks for each pixel.
  - IDENTICAL to the live picture, frame 15 (nvc): graph, debug-helloworld, libgs-draw, libgs-doublebuffer, gskit-basic,
    gskit-alpha, draw-texture and gskit-clut. draw-texture has 653470 textured pixels and 180 STQ triangles. gskit-clut
    has 4587520 textured pixels (PSMT8 with CLUT). No `ALLOW_FLAGS` is necessary. The fifth step adds gskit-clutcsm.
  - `core_random` FEATURES 16 adds IMAGE uploads and textured primitives (CT32 to T4, CLUT CSM1 and CSM2, TFX, TCC,
    TEXA, all wrap modes, FST and STQ). 144 random runs: picture and memory the same as the CPU GS.
  - 15 of 16 mutations of the new paths give a different result. The survivor removes the Z buffer term of
    `tex_overlap`: no random run puts a texture into the Z buffer range.
  - Flags: 1 is TME with a point or a line (drawn without texture). 7 is TRXDIR 1 or 2 (no read back and no local
    copy). 8 is not used (K48c removed the box limit of `gs_tri_stq`). 9 is an internal check of the filter mode (see the
    fifth step). Flag 11 no longer comes from the box size.
  - `gs_tri_stq` and `gs_sprite_uv` use the fp32 units (K43) and go through synthesis. The second `gs_clut`
    has 145 LUT and 130 FF, synthesis removes its RAM.
  Not done: texture on points and lines, TRXDIR 1 and 2, fog, AA1.
  Fifth step (2026-11-08): the bilinear filter (TEX1 MMAG = 1) on sprites and triangles. gskit-clutcsm frame 15 is
  IDENTICAL to the live picture.
  - `gs_texture` has the generic `LINEAR = true`. The core sends the TEX1 writes (0x14, 0x15) to it. The core
    keeps its own copy of MMAG for each context. Both copies change with the same pop.
  - The core has a second address unit, `gs_texlin_addr`, for the primitives with MMAG = 1. It gives the 4 texel
    addresses of one pixel in 4 consecutive clocks. All 4 addresses go into the address queue. Thus the core
    reads 4 words for each pixel.
  - Word timing: if `gs_texture` takes a sample at clock edge n, it needs the word of beat k after clock edge
    n + 16 + k. The word FIFO gives 4 words in 4 consecutive clocks from the edge n. The delay tap is `wdel(17)`.
    The nearest filter keeps `wdel(4)`.
  - The unit and its address unit take one sample in 4 clocks. The core takes the next item 4 clocks later. A
    sample enters only if the word FIFO holds its 4 words. At most 8 items wait between the address stage and
    the unit.
  - FST needs the float values s and t, not floor(s). `gs_sprite_uv` and `gs_tri_stq` have the new outputs
    `o_sf` and `o_tf` (RN(s) and RN(t) before the division by 16). STQ does not change.
  - The latency is 83 clocks, thus up to 21 samples are in the unit. The credit for the results is 24 for the
    bilinear filter (12 for the nearest filter). The FIFOs of the positions and of the results have 32 entries.
  - The filter mode changes only between two primitives, because each register write waits for an empty
    pipeline. `gs_texture` shows a change with samples in its pipeline (`o_mix`). The core sets flag 9 then. The
    flag stays 0 in all runs.
  - Rate: with a read latency of 1 to 8 clocks, a bilinear sprite of 20000 pixels needs 80248 clocks. This is 4.01
    clocks and 4 reads for each pixel. A latency of 12 clocks gives 4.39 clocks for each pixel, 24 clocks give 6.5.
    The nearest filter needs 1.008 clocks for each pixel.
  - IDENTICAL to the live picture, frame 15 (nvc): the 8 dumps of the fourth step and gskit-clutcsm. gskit-clutcsm has
    14 FST sprites and 4587520 bilinear pixels (PSMT8 with CLUT, 43.8 million clocks, 2221 s).
  - `core_random` FEATURES 16 writes TEX1 with each new texture and before about each third textured primitive. TEX1
    has MMAG = 0 or 1 and random LCM, MXL, MMIN, MTBA, L and K. A second random sequence makes the TEX1 values.
    Thus the other values of a dump do not change. FEATURES 32 (with 16) uses context 1 or context 2 for each
    textured primitive. Each context has its own TEX0, CLAMP and TEX1.
  - Random runs with the final files (agent runs): in 72 of 72 runs, picture and memory are the same as the CPU GS.
    Runs for each FEATURES value: 0: 8, 15: 8, 16: 8, 31: 8, 48: 8 and 24 more, 63: 8. Earlier runs with the same code: 56 more runs of FEATURES 16 and 31.
  - `gs_sprite_uv` (314 sprites, 204398 pixels) and `gs_tri_stq` (600 triangles, 23648 pixels) compare `o_sf`
    and `o_tf` with the float steps of `raster.cpp`: 0 errors. 12 mutations of the new outputs are KILLED.
  - 37 mutations of the bilinear paths of `gs_core` (`mut/gs_core_lin.mut`, run with core_random runs of FEATURES 16,
    31 and 48): 37 KILLED. 5 of them (the context 2) need FEATURES 48. Three mutations stop the address queue.
    The testbench ends them with the time limit.
  - Not tested: a latency above 8 clocks lowers the rate (tx_rcnt, PC_LIN and the FIFOs of 32 words limit it).
  Sixth step (2026-11-08): synthesis of `gs_core` (K43). The pictures and the memory are the same as before.
  - K43 gives the changes for synthesis and their clock cost. The changes are `TQ_DEPTH` 128, the tables of
    `gs_sprite_uv`, 2 register stages of `tex_overlap` and two RAM banks for the FIFOs. `gs_tri_stq` has a latency of 105 clocks since K48c.
  - IDENTICAL to the live picture, frame 15 (nvc): graph, libgs-draw, libgs-doublebuffer, gskit-basic, gskit-alpha,
    debug-helloworld, draw-texture, gskit-clut and gskit-clutcsm. 40 random runs (FEATURES 0, 15, 16, 31 and 48,
    seeds 1 and 2, 4 formats) are the same as the CPU GS (agent runs). For the run time, see K43.
  - `mut/gs_core_lin.mut` has 45 mutations now (8 new: credit of the triangle path, frame range of the overlap,
    IMAGE FIFO, result FIFO, register FIFO). The 2 mutations of the register FIFO need REGLIST quadwords: the dump
    gskit-alpha kills them, the random runs do not. 6 more mutations survive (gaps of the tests, listed in the file).

  Sixth step (2026-11-08): `gs_core` inside `gs_top` (K60). `gs_top_core_tb` writes the GIF quadwords of a dump into a GIF ring in
  DDR. The driver works like `gsfpga`: ring with wrap, one quadword free, GIF_WR_PTR after each chunk. The core draws through
  `gs_memarb` and `gs_mem` into the DDR model, and a register flush writes the cache. The testbench writes the DDR model as text, and
  `core_picture` makes the picture of it. The display path (`gs_pcrtc`, `gs_fbout`) makes a second picture, and the testbench compares it
  with the live PPM.
  - IDENTICAL to the live picture, frame 15 (nvc), from the DDR and from the display path: graph, debug-helloworld,
    libgs-doublebuffer, draw-texture, gskit-alpha, gskit-basic and libgs-draw. All 1 million words of the DDR are the same as in the
    memory of `gs_core_tb` (the compare is in the testbench).
  - Three random dumps (`core_random`, 60 primitives) give the picture and the whole memory of the CPU GS. The dumps are
    PSMCT32 with FEATURES 31, PSMCT16 with 63 and PSMCT24 with 15. Two more runs (PSMCT16 and PSMCT24) have a slow memory
    (latency up to 40, gaps 60 %). They also have a cache of 16 sets, bursts of 1 and a ring of 64 quadwords. The result is the same.
  - Time (clocks of the stream, `gs_top` and the memory of `gs_core_tb` with 75 % ready): libgs-draw 13.58 and 7.52 million.
    libgs-doublebuffer gives 14.72 and 5.73 million. draw-texture gives 20.20 and 16.00 million, gskit-alpha
    20.72 and 15.10 million. The misses of
    the cache (libgs-draw: 88184 of 10.7 million accesses) and the response delay of 4 clocks cost the difference. The DDR model has a
    random latency of 0 to 12 clocks. These numbers are not DDR timing.
  - Events of the dumps: the testbench scans the packets by itself. The 16 events of graph (SIGNAL, FINISH, LABEL) come in the same order
    with the same data. SIGLBLID and CSR are right.
  - No flag of the core is set in the dumps and in the random runs.
  - Phase E5: a PSMT4 IMAGE upload (single nibbles). The random dumps and the homebrew dumps have no such write. Without E5, the mutation
    "nibble mask not given" survived. A `gs_addr` in the testbench gives the byte and the nibble of each pixel.
  - Phase E6: a display frame and a sprite of 128 x 128 pixels run at the same time. The core writes all 16384 pixels. Between 8963 and
    16384 of them come while `gs_pcrtc` is busy (the test needs 4096). The frame ends without a drop. 64 pixels of the sprite in the DDR are right. This is no picture compare
    under load, because the frame shows a half drawn picture.
  - Mutations (nvc, one random dump with FEATURES 31 and the phases E1 to E6): 31 of 31 mutations of the wiring in `gs_top` are KILLED.
    21 of 21 mutations of `gs_events` are KILLED. The testbench finds all of them.
  - Three more mutations are equivalent by argument. One changes the byte enable of the core (the nibble mask has the
    same information). One changes the settle time of `gs_events` (1 clock in place of 4). The third mutation changes
    the reset of its counter at a take.
  - The 7 new mutations of `gs_regs` (CORE_STATUS) are KILLED. The list has 92 mutations, all KILLED.

- **K43 Vivado OOC synthesis of the GS units** (2026-11-07, `make synth-ooc`). Part xczu7ev-ffvc1156-2-e, Vivado
  2025.2. `ooc_synth.tcl` puts a register at each port and runs synthesis, place and route. Record ports become flat
  vectors (`ooc_wrap.map`). Ports of type unsigned or signed keep their type. The script reads only the files that
  the unit uses (`work.<name>`).
  - `gs_tri_stq`, `gs_sprite_uv` and `gs_core` (2026-11-08, 4.0 ns, call of `make synth-ooc`). The first versions did
    not go through synthesis. The study used scratch copies. The last three rows are the versions of the repository.

    | Run | Result | LUT | FF | DSP | BRAM tiles | WNS (ns) |
    |---|---|---|---|---|---|---|
    | `gs_tri_stq`, first version | BLOCKED, Synth 8-561 | - | - | - | - | - |
    | `gs_core`, first version | BLOCKED, Synth 8-561 | - | - | - | - | - |
    | `gs_tri_stq`, loop range fixed (wide integer) | FAIL | 47182 | 1239 | 28 | 0 | -46.533 |
    | `gs_core`, loop range fixed | FAIL | 110213 | 28325 | 71 | 0 | -47.635 |
    | `gs_core`, float functions replaced by XOR | FAIL | 31130 | 28268 | 45 | 0 | -0.161 |
    | `gs_tri_stq` with fp32 units | PASS | 14418 | 12619 | 28 | 0 | +1.194 |
    | `gs_sprite_uv` with two tables | PASS | 5883 | 6227 | 2 | 6 | +1.206 |
    | `gs_core` with both new units | PASS | 51508 | 48034 | 74 | 7.5 | +0.165 |

    - The range `0 to sh - 2` in `f_pack` was not a constant. Vivado stopped at the first module with an error.
      Then both old units had wide integer logic with up to 279 logic levels and 51 ns. `gs_sprite_uv` divided four
      times for each pixel.
    - `gs_tri_stq` uses the fp32 units of K56 (3 from_int, 11 mul, 8 add, 3 div, 2 to_int). Latency 91 clocks (the
      testbench counts 92), setup about 43 clocks. The outputs `o_sf` and `o_tf` come from a delay line of 34 clocks.
      3 seeds of 600 triangles: 0 errors. 26 of 26 mutations of `mut/gs_tri_stq.mut` are KILLED.
    - `gs_sprite_uv` does not repeat the float steps for each pixel. In `sprite()` of `raster.cpp`, s depends only on
      x, t depends only on y and q is one value. Thus the unit fills one table of s for each x and one table of t
      for each y (2048 words of 48 bits, block RAM). One chain fills them with one entry in each clock: from_int,
      divider (tx), multiplier, adder, then floor (FST) or a second divider (STQ). It has 2 dividers (the first
      version of the study had 4 dividers for each pixel and 11 k LUT). A sprite needs about 20 clocks of setup,
      61 (FST) or 90 (STQ) clocks of latency, then one clock for each x and each y. Then it gives one pixel in each
      clock with back pressure, the same as `gs_core` takes (nearest filter 1 pixel in each clock, bilinear
      filter 1 pixel in 4 clocks). 4 seeds, 314 sprites each: 0 errors. 34 of 34 mutations are KILLED.
    - `gs_core` changes for synthesis: `TQ_DEPTH` is 128 (the unit has 91 clocks of latency, the credit keeps 1
      pixel in each clock), `tex_overlap` has 2 register stages (`ovl_pipe`, `p_ovl` is ready 2 clocks after the
      vertex write, the texel path waits 2 clocks), the FIFOs of the register writes and of the results are two RAM
      banks with one write port each (no Synth 8-4767 any more, 3494 LUT as memory), and the FIFO of the register
      writes keeps the flags of HWREG, texture register and CLUT load. These changes give the same clocks and
      the same pictures. They remove the paths of `gs_sprite_uv` (18 and 16 levels) and of `tex_overlap` (15 levels).
    - Worst paths of `gs_core` at 4.0 ns: the area setup copy of `gs_tri_stq` (`r_q`, 7 levels, +0.165), the address
      unit of `gs_tex` (13 levels, +0.239), `gs_tri` (+0.255). The first run of the same design (with the pop logic
      without the head flags) had +0.049 on the path from `rd_ptr` through the FIFO to `gs_vertex`.
    - Cost in clocks: a textured triangle needs about 82 clocks more than before for the latency of `gs_tri_stq`
      (it was 9). A textured sprite needs about 80 (FST) or 110 (STQ) clocks for the tables, plus 1 clock for each
      x and each y. The pixel rate does not change. The dumps (frame 15, nvc) need the same number of clocks as
      before for graph, libgs-draw, libgs-doublebuffer, gskit-basic, gskit-alpha and debug-helloworld. The others
      change by less than 0.1 %: draw-texture 15993987 (before 15995905), gskit-clut 26812395 (before 26795255),
      gskit-clutcsm 43827076 (before 43809867).
    - The simulation is slower: the fp32 units work in each clock, also for a primitive without a texture. A dump
      needs about 2.3 times the run time of before (graph 33 s with the files before and 77 s with the new files,
      run at the same time on the same PC).
    - Not done: `gs_top` with the core (route between the units).

- **K65 FPGA design zcu106_hdmi_gs** (2026-11-08, PLAN M5ak).
  - `firmware/targets/zcu106/scripts/2025.2/zcu106_hdmi_gs.tcl` sets `::user_project_name` and runs the project script
    `zcu106_hdmi.tcl` of the base system (link in the same directory). Then it adds the GS to the block design. Thus no file
    of the base system is copied or changed. Build: `PLATFORM=zcu106 TOPLEVEL=zcu106_hdmi_gs FLOW=vivado make create build`.
  - `gs_top_axi.vhd` is the module reference. It is VHDL-93, because Vivado does not accept a VHDL-2008 file as the
    top of a module reference. Vivado finds the interfaces from the port names and the `X_INTERFACE` attributes.
  - Items: `gs_clk` (MMCM, 200 MHz from `pl_clk0`), `gs_rst`, `gs_lite` (smartconnect `M_AXI_HPM1_FPD` to the
    registers at 0xB0000000). Also `gs_axi` (smartconnect, the 3 masters to `S_AXI_HP2_FPD`) and `irq_cat` input 6.
  - The masters see only the low DDR (2 GB). QSPI and OCM are excluded. The high DDR has no path from a 32-bit master.
  - Clock: the `BOOT.bin` on the card belongs to another design. Its FSBL does not set the PL clocks of this design
    (`firmware/targets/zcu106/sw/hdmi/README.md`: `pl1_ref` stays at 9.375 MHz). Thus the GS clock comes from an MMCM on `pl_clk0`.
    `M_AXI_HPM1_FPD` and `S_AXI_HP2_FPD` are 128 bits wide, the reset width of the PS. Not checked on the board.
  - Environment of the script: `GS_MHZ` (200), `GS_MEM_MB` (1792 = 0x70000000), `GS_CORE_EN` (1), `GS_HDL_DIR`.
  - Synthesis of `design_1_gs_0` (OOC in the block design, 2026-11-08): 60420 LUT, 52254 FF, 31.5 BRAM, 74 DSP,
    0 critical warnings. Two warnings are expected. Synth 8-6430 (collision of `cl_addr` in `gs_core`): the core
    writes `cl_addr` only in CF_COLLECT. It reads `cl_addr` only in CF_FETCH, thus never in the same clock. Synth 8-13161
    (RAM of `shadow` removed): the shadow `gs_clut` gives only the load addresses, its CLUT RAM has no load.

- **K105 The four textured pixel lanes do not fit into the XCZU7EV** (2026-11-11, M10 build).
  - The build with all parts needed 325774 LUTs (device: 230400). place_design stopped (UTLZ-1).
  - Synthesis of `gs_core`: `gs_tri_qtex` 145927 LUTs (4 `gs_tri_stq` of about 18000, `gs_quad_tex` 64384), `gs_tri_quad` 35777. `gs_quad_path` 40662.
  - The setup units of one `gs_tri_stq` (division of the area, edge products) are only about 6000 LUTs. A shared setup saves at most 18000.
  - Rule: `GS_QTEX=0` builds without `gs_tri_qtex`. Then the old path draws the textured triangles.
  - OOC implementation at 5 ns (2026-11-11, FAST and COMPACT): `gs_tri_qtex` 149465 LUTs, 84851 FFs, 184 DSP, 132.1 MHz (22 levels, lane cache to `gs_texl2`). `gs_quad_path` (NB 8) 35910 LUTs, 162.7 MHz. `gs_tri_quad` 35561 LUTs, 233 MHz.

- **K115 Timing limits of the routed M10e design** (2026-11-11, routed checkpoint, PLAN_PERFORMANCE to 4.5).
  - Rule: a clock above 200 MHz needs register stages in the URAM cascade and tables in LUTRAM.

- **K123 A long URAM cascade chain fails the 200 MHz timing, short chains close it** (2026-11-11, PLAN_PERFORMANCE, route, board).
  - Each bank of `gs_pstore` had one cascade chain of 24 URAM blocks. The worst paths went to the cascade input of the blocks.
  - The attribute `cascade_height` on the URAM array sets the chain length (generic UCAS, build value `GS_URAM_CAS`).

## 6. ps2-native-recomp: build and runtime

- **K13 Compiler.** Only clang builds the project (17 or newer, with `<format>`). The vector units use
  `__builtin_elementwise_min` and `__builtin_reduce_or`, which GCC does not have (`scripts/cxx.sh`).
  The fork says that `-ffp-contract=off` is necessary, because a fused multiply-add changes the results of the vector units.
  AArch64 always has a fused multiply-add, thus the aarch64 build always uses `-ffp-contract=off`.
  - A counter-test with `-ffp-contract=fast` on aarch64 gave PASS for `test_vu_codegen` and `fpu_half_damage`.
    Thus these tests do not find the effect. Keep the option.

- **K14 Downloads.** `scripts/setup.sh --native-only` downloads wgpu-native (SHA-256 pinned for linux x86_64 and aarch64)
  and builds `eerecomp` and `vurecomp`. `scripts/autotests.py` gets the list of ps2autotests from the GitHub API.

- **K15 Node.js 18.** `scripts/test_vu_codegen.py` runs WebAssembly code with tail calls (opcode `0x12`).
  Node.js 18.19 of Ubuntu 24.04 stops with `Invalid opcode 0x12 (enable with --experimental-wasm-return_call)`.
  `NODE_OPTIONS` does not accept this V8 flag (exit 9). Put a `node` wrapper first in `PATH` that adds
  `--experimental-wasm-return_call`.
  - Node.js 22 (the CI) does not need the flag. The Wasm path is only for the web target.

- **K18 GNU ld, sysroot and linker scripts.** `libc.so` and `libm.so` of glibc are linker scripts with absolute
  paths (`/lib/aarch64-linux-gnu/libm.so.6`). GNU ld adds the sysroot to these paths only if the script is physically
  in the sysroot. If the sysroot contains a link to the root file system, ld does not add it and does not find the file.
  `firmware/recomp/scripts/sysroot.sh` writes copies with the prefix `=` (sysroot) into `<sysroot>/ldscripts`.

- **K19 Runtime translation (ee-live).** If the build does not have the code of an address, the runtime writes C++,
  starts a C++ compiler, and loads the library (`runtime/src/ee_live.cpp`). `PS2_VU_CXX` names the compiler.
  On the PC with qemu, this must be `cxx-aarch64.sh`, else the library is x86-64 and does not load.
  On the board, this feature needs clang in the root file system (not installed now).

- **K20 qemu-aarch64 and child processes.** `qemu-aarch64 -L <sysroot>` applies only to the first process.
  A child process starts through binfmt_misc without `-L` (`ps2savetest`). Set `QEMU_LD_PREFIX=<sysroot>`.

- **K70 GS data paths of the runtime and the events** (2026-11-08, PLAN M6).
  - All GIF data goes through `gif::transfer` (`gif.cpp:267`), the render queue (`gif.cpp:183`, `gif.cpp:190`) and
    `gif::render` (`gif.cpp:261`). The tap hook is at `gif.cpp:262`, before the CPU unpack. Sources: DMA channel 2
    (`dmac.cpp:100`), GIF FIFO (`hw.cpp:384`), VIF1 DIRECT (`vif.cpp:453`), XGKICK (`vu_micro.cpp:449`, `vu_micro.cpp:475`).
    MSKPATH3 and the PATH3 hold are done before the hook. The line numbers refer to the pin `14665c7`.
  - SIGNAL, FINISH and LABEL come from a scan on the emulation side (`gif.cpp:126` to `gif.cpp:133`, `gs.cpp:895`,
    `gs.cpp:906`). CSR, IMR and the display registers are registers of the runtime (`gs.cpp:1111`, `gs.cpp:1121`).
    The VSYNC interrupt comes from the EE time (`system.cpp:393`, `hw.cpp:135`, `hw.cpp:136`). Thus a GS backend needs no
    event path to the EE, and the FPGA vsync is only for the pace.
  - `cpu_raster()` (`gs.cpp:58`) stops the raster, the IMAGE writes, the CLUT loads and the local copy (`gs.cpp:873`).
    The GIF unpack and the registers continue. The GPU mode uses it, and the FPGA backend uses it too.
  - TRXDIR 1 reads `gs::memory()` (`gs.cpp:1037`, `gs.cpp:1072`). `--frames-dir` reads `gs::memory()` through
    `display()` (`gs.cpp:1253`, `system.cpp:392`). A backend that draws must copy its memory into `gs::memory()` first.
  - For each format, one IMAGE transfer of 64 x 32 PSMCT32 pixels writes exactly one page of 8 KiB. The transfer uses
    DBP = page x 32 and DBW 1. The data order is `address32(dbp, 1, x, y)`. Thus a host can write any page of the GS memory with IMAGE
    transfers (unit test 8 of `test_fpga_backend`: 4 MiB equal).

- **K78 gsKit waits for the vsync with a loop on GS CSR** (2026-11-08 14:30, PLAN M6e).
  - A SIGPROF sampler (LD_PRELOAD, 1 kHz, no perf on the board) gave: 36 % `slow_ld64`, 28 % `resolve`, 13 %
    `gs::read_privileged`, 7 % `hw::read64`. `gsKit_vsync_wait` reads CSR until VSINT is set. The vsync comes from
    the EE clock (K70), thus the loop ran 5.9 million EE cycles for each frame.
  - The runtime skips a fixed-point loop on INTC_STAT (`hw.cpp`, `spin_watch`). A CSR read went through `resolve()`,
    which increments `g_slow_seq`, thus the watch always started again.
  - Fix in the fork: `memory.cpp` gives `slow_ld32` and `slow_ld64` of the physical address `0x12001000` a short way to
    the new `hw::read_gs_csr()`, which calls `spin_watch`. The skip is cycle-exact (comment in `hw.cpp`).

- **K81 Keyboard and game controller for programs without a window** (2026-11-08, GoW2 on the board).
  - The runtime with `PS2_GS=fpga` has no window, thus SDL gives no input. `runtime/src/evdev_pad.cpp` of the fork
    reads `/dev/input/event*` in one thread and sets pad 1 (`ps2::set_pad_*`, port index 0). It scans for new devices
    each second. Thus a uinput device that starts after the program also works. `PS2_EVDEV=0` stops the thread.
  - Keyboard: arrows are the D-pad, WASD is the left stick, IJKL is the right stick. Space or Enter is cross, E is
    circle, U is square, O is triangle. Left Shift is L1, F is R1, Q is L2, R is R2, X is L3, C is R3. Esc is start, Tab
    or Backspace is select.
  - Game controller (`BTN_SOUTH` or `BTN_GAMEPAD`): the 4 face buttons, shoulders, triggers with pressure (`ABS_Z`,
    `ABS_RZ`), sticks, `ABS_HAT0` and the D-pad buttons. The dead zone of the sticks is 0x70 to 0x90.
  - A remote keyboard sends keys through `ssh -T -o BatchMode=yes fpga@<board>` to a uinput program on the board.
    The NFS root needs 3 items: `/dev/uinput` in group `input` (udev rule `60-uinput-input.rules`), `fpga` in group
    `input`, and the public key of the remote computer in `/home/fpga/.ssh/authorized_keys`. `make install` of
    `FLOW=netboot` writes the first two. It writes the key only with `RECOMP_SSH_KEYS=<file>`.
  - If different root file systems boot with the same board address, each has a different SSH host key. Then the SSH
    client stops with "Host key verification failed". Remove the old key with `ssh-keygen -R <board-ip>`.
  - A run with `--press` sets the pad in each frame up to the last press. Then the keyboard has no effect.

- **K89 GoW2 with `PS2_THREADS=1`: three threads, the result stays exact** (2026-11-08, cpu-par agent, board 17:15
  to 17:30).
  - The runtime already has a thread mode. `PS2_THREADS=1` runs three threads. The first thread runs the emulation
    (EE, VU0, IOP). The second thread runs the vector units (VIF1, VU1 microprograms, order of PATH1, PATH2 and
    PATH3). The third thread runs the render part (GIF unpack, CPU GS registers, FPGA backend with the ring writes).
    The default is off: with one core it is about 15 % slower.
  - Fixes of the fork series: `ctc2 CMSAR1` with the VU thread ran as MSCAL through VIF1 (TOP, ITOP and DBF changed).
    A headless run with threads stopped with two frames in the rings (last picture lost, short model dump, TSan
    reports). The VU thread counts the GS signals in PATH1 and in PATH3 data that MSKPATH3 holds. Only these
    cases are not exact with threads (GoW2 and the 13 homebrew programs: 0). `PS2_TIME` shows the CPU time of each
    thread.

- **K96 GoW2 with threads and the FPGA GS: the picture read-back of `--frames-dir`** (2026-11-08, thr agent, PLAN O19,
  x86-64 with a timed model, board 2026-11-08).
  - Cause: the headless run with threads called `gs::display` for each picture on the render thread. `save` then kept
    only the requested pictures. With the FPGA GS, each call does `Fpga::sync_memory` for 4 MiB: GIF idle, `MEM_CTRL`
    FLUSH, then 524288 loads from device memory. The GS gets no new data in this time.
  - The model did not show the problem: it reads the ring at once, and its memory is normal cached memory.
  - Test aid: `PS2_GS_FPGA_MODEL_QW_NS` gives the model GS a time for each quadword. `PS2_GS_FPGA_MODEL_LOAD_NS` gives
    a time for each 64-bit load. The dump does not change. The backend now shows the count of the complete syncs.
  - Fix: `render_pending` reads a picture only if `frame_capture_requested` is true for its frame.
  - Rule: use the same arguments in the two modes of a comparison. A debug output can change the time of only one mode.

- **K293 Game image: the US DVD-9 of GoW2 (SCUS_974.81)** (2026-12-05, host x86-64, board VU44, `vu/ps2run-p61t`).
  - Decision of the user (2026-12-05): use the US DVD-9 image from now on. It has two layers (8533671936 bytes, layer 1 at sector 2083872). `PART2.PAK` is on layer 1.
  - The runtime reads the second layer (`disc.cpp`). `PS2_DISC_CHECK=1` gives the FNV-1a sums of 10 sectors (layer 1, the 4 GiB line, the first and the last sector of `PART2.PAK`). The sums are equal on the host, on the board (NFS) and in a Python read of the image. PASS.
  - The game shows one message: `989 ERROR 55 84000002 0 0 0` from the sound library on the IOP, after "vag bank initialised". It comes in each run from the boot (host and board). The meaning of the code is not known. The sound of the menu and of the game is not examined. Open item O29.
  - Saved state: a host run from the boot with `sbp/presses.txt`, `--save-state 8900:<file>` gives `sbp/s8900.state`. The frames 9000 to 11100 of the boot run and of a run from the state are equal, EE cycles 55545314400 in both.
  - Board, VU44 (`m15/us44.sh`): fight frames 9500 to 11200 with `vu/ps2run-p61t` 27.02, 27.03 and 27.04 ms (`vu/ps2run-p60h`: 27.19 to 27.20 ms). Emulation thread 26.91 to 26.94 ms. EE cycles 55545314400, equal to the host. Title menu (`m15/menu.sh`, one run): 20.28 ms.
  - Pictures: the board run `sbp/gamel.sh us44a` gives 8 pictures (frames 9000 to 11100) in `sbp/f_us44a`. A host run of the CPU GS from the same state with `PS2_GS_SPR_FIXED=1 PS2_GS_TRI_FIXED=1 PS2_GS_LIN_FIXED=8` gives 8 of 8 equal pictures (`cmp`). PASS. Thus `sbp/f_us44a` is the reference.
  - Rule: the fight results up to K292 (`sbp/f_q17`, EE cycles 55545375724) are an earlier workload. Compare new results only with the reference `sbp/f_us44a` and EE cycles 55545314400.
  - Rule: the reference of the CPU GS for the board needs `PS2_GS_SPR_FIXED=1 PS2_GS_TRI_FIXED=1 PS2_GS_LIN_FIXED=8`. Without these variables 8 of 8 pictures differ in about 30000 pixels.

## 7. Homebrew programs

- **K23 Limits of the runtime** (found with the gsKit examples). The runtime has no GS timing.
  `gskit/vsync` counts 7402 frames in 50 vsyncs and does not stop. `gskit/modetest` uses the HIRES mode and gives no picture.
  `gskit/cube` and `gskit/pixelperfect` do not compile against the gsKit of the Docker image.
  - These 4 examples are not in `HOMEBREW_SAMPLES`. `graph` stops the video output after some frames, thus `--frame-at 15`.

## 8. Simulation and test tools

- **K28 GS dump and replay** (2026-11-07, `make homebrew`, then `make gsreplay`). The x86-64 run writes a GS dump of
  each sample (`PS2_GS_DUMP`, format FRGSDUMP v1, fork `docs/gs-dump.md`). `ps2gsreplay` replays a dump with the CPU GS
  only, without the EE, and writes the pictures as `ps2run --frames-dir` does.
  - The register event (`wants_registers`, `reg`, `image`) gives the reference of `gif_unpack` (K31).
  - Limits: a state load (`STATE LOADED`) stops the replay with an error. The dump has no data after the last vsync
    in a picture. The thread mode of the GS gives the same records, the order of the paths is the order of
    `gif::render`.

- **K30 Trace of GS register writes.** `PS2_TRACE_GSSEQ=<n>` of the fork writes `[gs] w <reg> <value>` for 100000
  writes from write number n. For PACKED, the line has the register descriptor and only bits 63..0 of the quadword.
  RGBAQ, ST, UV and FOG of PACKED change the state without a line. Thus the trace is not a reference for a GIF unpacker (PLAN M5d).

- **K53 Mutation tests that you can repeat** (2026-11-07, `make mutate`). `hdl-mutate.sh UNIT [MUTATION]` reads
  `firmware/recomp/hdl/gs/mut/<unit>.mut`: each mutation has a name, the original text (it must occur one time) and
  the replacement. The script runs the unit without a change first (baseline), then each mutation with the testbench
  and the vectors of `make sim`. It checks with sha256 that no source file changes.

  First state: 9 units, 132 mutations, all KILLED, about 33 minutes. Two gaps: `gif_unpack` ignored `i_reset` and
  `gs_xfer` had no TRXDIR 2 in the vectors. Four mutations of `gs_tri` are equivalent (a tie case that the box
  removes, area 0). This is an argument, not a proof.

  Second state (2026-11-08): 18 units in `MUTATE_UNITS`. `gif_vectors` starts about 1 random packet in 8 with a GIF
  reset. `xfer_vectors` writes TRXDIR 1, 2 and 3 in 10 % of the transfers (TRXDIR 2 with RRW or RRH 0). Both gaps
  are closed (`reset_ignored`, `trxdir_one_bit` KILLED). The script knows the helper files and generics of the 9
  newer units. Results of the new lists: `gs_clut` 20, `gs_texfn` 19, `gs_pixel` 14, `gs_line` 16, `gs_pcrtc` 14,
  `gs_xcopy` 18, `gs_texture` 16, `gs_sprite_uv` 13, `gs_tri_iip` 21, all KILLED.
  - The lists do not keep a mutation that survives. Each list has a comment at the end with the survivors: equivalent
    (an argument) or a gap of the vectors. The directed frames close the gaps of `gs_pcrtc` (K47).
  - A mutation that does not end costs the full `MUT_TIMEOUT`. Three such mutations are not in the lists.
  - A change of a unit makes the original texts of its list old (ERROR). After a change, update the list.
  - bash reads `hdl-mutate.sh` during the run. A change of the script during a run gives a syntax error (gs_sprite,
    2026-11-08). For a long run, use a copy of the script with a fixed `root`.

- **K64 nvc in place of GHDL mcode** (2026-11-08). `/usr/local/bin/ghdl` (5.0-rc5) has the mcode back end: `gs_core`
  runs at about 3000 clocks per second. nvc 1.23.1 is built from source against LLVM 18 and installed in /usr/local.
  The old nvc 1.9 needed libLLVM-14, which Ubuntu 24.04 does not have. Same result, much faster:
  - `gs_tri_iip_tb` (1000 vectors): GHDL 122.3 s, nvc 6.4 s. `gs_top_tb` configuration 1: GHDL 91 s, nvc 12 s.
  - `nvc-ghdl.sh` takes the GHDL command line (-a, -e, -r) and runs nvc. nvc sets generics at elaboration, thus the
    script keeps the generics of -e and elaborates in -r. A large testbench needs a larger heap (`NVC_HEAP`, default 1g).
  - The Makefile and `hdl-mutate.sh` use nvc if it is installed. `GHDL=ghdl` selects GHDL again.
  - Full `make sim` with nvc: 2953 s, 140 PASS, 0 FAIL (2026-11-08 07:49). GHDL needed more than one hour for less. Mutation runs of 28 units
    with nvc and `MUT_JOBS=12`: 816 of 816 KILLED in 10 minutes (log `firmware/build/logs/mutate-nvc-20261108.log`).
    `gs_fbout` and `gs_top` after the burst path: 85 and 38 KILLED. All 30 units: 939 of 939.

- **K72 Offline tests of the FPGA GS backend** (2026-11-08, PLAN M6).
  - The backend has a model of the register block (`PS2_GS_FPGA_MODEL=<file>`). The model reads the GIF ring at once
    and writes the ring content, each CSR RESET and each vsync as a GS dump. `gs-fpga-case.sh` compares this dump with
    the dump of the CPU GS of `make homebrew` (`gsdump_cmp.py`) in 5 steps.
  - The homebrew programs have no path interleave, no TRXDIR 1 and no TRXDIR 2. Only the unit test covers these paths.
    The display code (live, copy, change of the PAL bit) has no offline test: NOT RUN until M6e.

- **K98 Two simulation levels: `SIM_LEVEL=quick` (default) and `full`** (2026-11-08, request of the user).
  - `make sim` with all vectors and dumps takes hours. `gs_top_core_tb` with the dumps of frame 15 needs 600 s
    (graph) to 5100 s (gskit-basic) for each run. It simulates 10 to 20 M clocks of the full GS with nvc.
  - `quick` uses `SIM_PCT` = 10 percent of the random vectors (`sim_n` in the Makefile, at least 1) and short lists.
    The lists are: gs_core dumps graph and draw-texture, gs_top_core graph and debug-helloworld (stress generics), one random dump
    for each memory mode. The output goes to `hdl-quick`, the output of `full` to `hdl`.
  - `make mutate` with `quick`: a mutation that survives runs again with the vectors of `full` (`MUT_FULL_OUT`).
    Without these vectors the result is FAIL.
  - Run `SIM_LEVEL=full` before a bitstream. A value on the command line has priority over the level.

- **K129 A simulation of one game frame shows the limit of a path before an HDL change** (2026-11-12, PLAN_PERFORMANCE, simulation, route, board).
  - `gsdcut.py` cuts one frame of a GS dump. `gs_core_tb` with PERF_CLASS and a memory that is always ready runs it in about 25 minutes (nvc).
    The class counters of the frame agree with the board mean (7.57 M against 7.99 M busy clocks).
  - A probe process in a copy of `gs_core.vhd` splits a class: phases of the tile primitives, the causes of "busy without a primitive".
  - `p_ovl` has no value for a primitive without texture. Use it only together with the kind of the primitive (`ttr_sel`).
  - One texture lane has 34.5 block RAM tiles. 32 of them are the 4 data copies of its cache with a fill of 16 words in one clock.
    A block RAM gives 36 bits for each port. Thus the width of the fill write sets the block RAM count, not the depth.

- **K137 Logs of the simulation can fill the disk** (2026-11-12, host).
  - The `numeric_std` metavalue warnings of nvc made `gs_core.log` files of up to 15.8 GB each (363 GB in one night).
  - Fix: the runs use `--ieee-asserts=disable` (nvc: `--ieee-warnings=off`).
  - Rule: delete logs, work libraries and scratch data after the evaluation. Keep no copy of old results. Check `df -h /` after each batch.
- **K226 The ASD-STE100 engine gives many false notes on Markdown tables. Only the hard rules stop `make test`** (2026-11-21, host, clone `384d7d5`).
  - `bin/ste.js check --strict` of the clone reads code, tables and paths as text. It found 2956 noun clusters and 579 long sentences in the 10 Markdown files. Most of them are table rows, commands and file names.
  - `firmware/recomp/scripts/ste-check.mjs` removes code blocks, inline code, links and text in double quotes. It checks each paragraph, list item and table row alone and gives the line number.
  - Errors: unapproved words, semicolons, contractions, Latin abbreviations, phrasal verbs, perfect and progressive tenses, and a passive voice with "by". Notes: sentence length, noun clusters and paragraph length.
  - The first run found 32 errors in 5 files. All are fixed. A path such as `/etc/hosts` outside of backticks gives the unapproved word "etc".
  - Rule: write new text with the hard rules. Use the notes (`--all`) as a guide for a rewrite, not as a gate.

## 9. GS units

- **K29 gs_addr in GHDL** (2026-11-07, GHDL 5.0.0-rc5, VHDL-2008). `make sim` makes 36640 vectors: all 13 pixel
  formats, edge values of x, y and BW, and 20000 random values. The expected address comes from the swizzle tables of
  the CPU GS (`gs::swizzle_tables`) and the page rule of `gs.cpp`. The generator also reads each pixel with
  `gs::read_pixel` from a memory with a known pattern (3 patterns). The tables and `read_pixel` agree for all vectors.
  The simulation gives 0 errors.

  A changed bit in the 4-bit layout (`tbl` inverted) gives FAIL. Thus the testbench finds
  errors. The unit is not synthesized: no timing and no resource values.
  The page rule needs a multiplier (page row x pages in a row, 7 x 6 bits).

- **K31 gif_unpack in GHDL** (2026-11-07). `gif_vectors` replays a source through the CPU GS with a tap backend.
  The backend records the GIF quadwords (stimulus) and the register writes and image quadwords (expected, PLAN M5d).
  Sources: the first 200000 quadwords of each of the 13 homebrew dumps, and 5000 random packets.
  All 14 sets PASS, 0 errors (draw-teapot: 207312 quadwords, 414310 writes, gskit-fb: 199072 image quadwords).

  The dumps contain PACKED on path 1 and 3, REGLIST, IMAGE and PRE, but only the PACKED descriptors RGBAQ, ST, XYZ2
  and A+D. The random packets add PRIM, UV, XYZF2, XYZF3, XYZ3, FOG, ADC, other registers, path 2, NLOOP 0 and
  mixed parts of the three paths. They draw only points and use A+D only for a safe set of registers.
  Two changes in the VHDL (ADC inverted, no Q reset at a tag) give FAIL with the random packets
  (4179 and 2179 errors). They give PASS with the dump of draw-texture. Thus the random packets are necessary.

- **K32 gs_vertex in GHDL** (2026-11-07). `vertex_vectors` sends random register writes into `gs::write` of the CPU GS.
  It links with `-Wl,--wrap=<raster::draw>` and records the state and vertices that `kick()` gives to the rasterizer.

  Two checks in the generator, 0 errors. `primitives_drawn()` grows by the number of `raster::draw` calls. The
  vertices agree with the queue before and after the write. Result: 292747 writes, 90449 primitives of all 8 types, 0 errors.

  Rules: PRIM sets count 0. A vertex takes RGBA and Q from RGBAQ (not from the Q of ST). XYZ3 and XYZF3 move the queue
  as XYZ2 does, but without a primitive. Strip: q0 = q1, q1 = q2. Fan: q1 = q2.

  The attributes come from PRIM if
  PRMODECONT AC = 1, else from PRMODE. CTXT selects XYOFFSET_1 or XYOFFSET_2. 7 mutations give FAIL.

  Limit: one write in each clock. REGLIST of gif_unpack gives two writes in one clock, thus a FIFO is necessary between them.

- **K33 gs_sprite in GHDL** (2026-11-07). `sprite_vectors` draws each sprite two times through `gs::write` of the
  CPU GS, on a memory pattern A and on A xor 0xFF. The expected bytes are the bytes that change. ALPHA, ZBUF, DTHE and
  COLCLAMP get other random values in the two runs, and the results are the same. Thus these registers have no effect here.

  2497 edge cases and 3000 random sprites, 11 frame formats, FBW 0 to 63, FBP 0 to 511. Seed 20261107: 5497 sprites,
  9260794 bytes, 0 errors. Seed 4711: 10496430 bytes, 0 errors. 6 mutations give FAIL. One write in each clock.

  Rules of the CPU GS: the colour of a SPRITE is the RGBAQ of the second vertex (IIP has no effect). The pixels are from
  ceil(min) to ceil(max) - 1, then SCISSOR clips them. In integers: (d + 15) >> 4 with d = X - OFX. A sprite without a
  pixel centre draws nothing.

  After a reset PRMODECONT is 0, thus the attributes come from PRMODE: a test must write
  PRMODECONT = 1. The CPU GS does not use DTHE (the PS2 dithers 16-bit output). PSMZ16 writes bits 15..0 of the colour
  without the 5-5-5 packing of PSMCT16. PSMCT24 and PSMZ24 do not change byte 3. Not done: texture, alpha blend, fog,
  tests, Z, AA1, FBMSK, the 4-bit formats.

- **K34 gs_ztest in GHDL** (2026-11-07). `ztest_vectors` draws 1x1 sprites with TEST and ZBUF through the CPU GS. It
  reads the Z word and the frame pixel before and after. 4 Z formats x 4 ZTST x ZTE x ZMSK x alpha result x 144 Z pairs,
  then 20000 random cases: 38432 pixels, 0 errors. 3 mutations give FAIL. Latency 2 clocks, one pixel in each clock.

  Rules of the CPU GS (`raster.cpp`):
  - The Z of a sprite is the Z of the second vertex. A Z above the format maximum saturates, the unit does not cut bits.
  - ZTST 0 is NEVER, 1 is ALWAYS, 2 is GEQUAL, 3 is GREATER, all unsigned. A failed test writes no colour and no Z.
  - ZTE = 0 writes the colour, but it does not write Z.
  - PSMZ24 keeps byte 3 of the word. PSMZ16 and PSMZ16S write only the half word.
  - FBMSK has no effect on Z. ZMSK has no effect on the colour.
  Not done: Z formats with a bad PSM field (the unit sets `o_unsup`), AFAIL RGB_ONLY and ZB_ONLY, XYZF2, Z and frame in
  the same page.

- **K35 gs_xfer in GHDL** (2026-11-07). Host to local transfer (TRXDIR 0) with BITBLTBUF, TRXPOS, TRXREG. `xfer_vectors`
  sends random transfers in all 13 formats and 3 bad PSM values through the CPU GS. Result: 2200 transfers, 996904 pixels,
  0 errors with GAP 0 and with GAP 20 (20 % clocks without data). 5 mutations give FAIL. The unit writes one pixel in each
  clock (lowest rate of a large group 0.958 pixels for each clock).

  Rules of the CPU GS (`gs.cpp`):
  - Each TRXDIR write sets the position to 0 and discards the bytes of a part pixel. Only bits 1..0 of TRXDIR count.
  - RRH = 0 writes one row. RRW = 0 writes nothing, but the transfer stays active and discards the data.
  - The position wraps at 2048. The 4-bit formats use the low nibble first. 24-bit pixels can cross quadwords.
  - A bad PSM uses 32 bits and the PSMCT32 layout.
  - The CPU GS reads BITBLTBUF, TRXPOS and TRXREG at each pixel. The unit reads them at the TRXDIR write.
  The unit waits until the old buffer is empty before it starts the next TRXDIR. A mutation shows that this rule is
  necessary. Not done: TRXDIR 1 and 2, a FIFO between `gif_unpack` (no back pressure) and `gs_xfer`, Vivado synthesis.

- **K37 gs_ptest in GHDL** (2026-11-07). Fog, alpha test (ATE, ATST, AREF, AFAIL), destination alpha test (DATE,
  DATM) and FBA, with the frame mask of PSMCT32, CT24, CT16 and CT16S. `ptest_vectors` draws 1x1 sprites through the CPU
  GS: 8672 directed and 30000 random pixels, 0 errors. 9 mutations give FAIL. Latency 2 clocks, one pixel in each clock.
  Rules of the CPU GS (`raster.cpp`):
  - The order is texture, fog, alpha test, DATE, Z test, blend, write. The alpha test uses the alpha after fog.
  - Fog: channel = (F x C + (255 - F) x FOGCOL) >> 8 for R, G, B. The shift cuts, F = 255 and C = 255 give 254.
  - AFAIL KEEP writes nothing. FB_ONLY does not write Z. ZB_ONLY does not write the colour. RGB_ONLY does not write Z
    and keeps the alpha byte.
  - DATE compares the destination alpha bit with DATM. For PSMCT24 this bit is always 1. A failed DATE writes nothing.
  - FBA sets alpha bit 7 in all formats.
  `o_z_allow` of `gs_ptest` connects to `i_z_allow` of `gs_ztest`. Not done: texture, interpolated F, the chain of both
  units, frame formats other than the four.

- **K38 gs_blend in GHDL** (2026-11-07). Alpha blend (ALPHA A, B, C, D, FIX), PABE, COLCLAMP, FBA, FBMSK and the
  RGB_ONLY alpha mask, for the 8 FRAME formats. `blend_vectors` draws 1x1 sprites through the CPU GS. It also compares
  with a model of `raster.cpp`. A third run uses random values in DTHE, DIMX, AA1, TEXA, FOG and other
  registers: the result does not change.

  Seed 20261107: 42912 cases, 0 errors. Seed 7: 102912 cases, 0 errors.
  16 mutations give FAIL. Latency 5 clocks, one pixel in each clock.
  Rules of the CPU GS (`raster.cpp`):
  - The blend is on if ABE = 1 and (PABE = 0 or alpha bit 7 = 1). Without the blend, COLCLAMP has no effect.
  - Channel = (((A - B) x C) >> 7) + D with an arithmetic shift, no rounding. C = 3 (reserved) gives FIX.
  - COLCLAMP = 1 clamps to 0..255. COLCLAMP = 0 keeps bits 7..0.
  - The destination alpha of PSMCT24 is 0x80. PSMCT16 gives 0x80 if bit 15 is set. PSMZ24 and PSMZ16 give 0.
  - The 16-bit pack takes bits 7..3 of each colour, without rounding.
  - The CPU GS has no dither. A real GS dithers 16-bit pixels with DTHE = 1. Thus the unit does not dither.
  The output `o_need_dst` is 0 if the result does not use the destination. Then the memory stage can skip the read.

- **K39 gs_tri in GHDL, and the float weights of the CPU GS** (2026-11-07). `gs_tri.vhd` gives the pixels of a
  triangle with one colour (IIP 0). `tri_vectors` draws on two memory patterns and reads the written pixels. 7302
  triangles (grid, half pixel steps, random, thin, area 0, shared edges, SCANMSK), 300160 pixels, 0 errors, also with
  random back pressure. 6 mutations give FAIL. Two more mutations change only a case that the box removes.

  Rules of the CPU GS (`raster.cpp`):
  - The position is (X - OFX) / 16 in 12.4. The sample point is (x, y), not the pixel centre.
  - The box is ceil(min) to ceil(max) - 1, then SCISSOR. Area 0 draws nothing.
  - A pixel is inside if all three edge values are above 0. An edge value of 0 counts if gx > 0, or gx = 0 and gy > 0.
  - Two triangles with a shared edge never write the same pixel (285 pairs).
  - IIP 0 uses the colour of the last vertex. SCANMSK 2 removes the even rows, SCANMSK 3 the odd rows.

  The CPU GS makes Gouraud colour, Z, fog and texture coordinates with float weights (1.0f / area). This is not an
  integer rule, thus a VHDL unit cannot be equal bit for bit with integer logic. A real GS uses fixed point values.
  Decision: PLAN D17 (fixed point reference, O6). The unit scans the full box: a thin triangle gives 0.29 pixels for each clock.

- **K44 gs_pixel: the pixel pipeline in GHDL** (2026-11-07). `gs_pixel.vhd` connects `gs_ptest`, `gs_ztest` and
  `gs_blend` (latency 7 clocks, no stall). `pixel_vectors` draws 1x1 sprites with all functions at the same time and
  directed cases where the stages interact. 50124 pixels, 0 errors for 2 seeds, with 0 to 3 idle clocks between pixels.
  7 mutations give FAIL. Connection rules (the result is equal to the CPU GS only with these rules):
  - The frame word comes from `gs_blend` only. `gs_ptest` gives the fogged RGB, the frame write enable and `o_z_allow`.
  - The alpha into `gs_blend` is the source alpha without FBA. PABE and C = As use the alpha before FBA.
  - `i_keep_alpha` of `gs_blend` comes from the alpha bits of the `gs_ptest` mask. Thus the AFAIL logic is in one unit.
  - A failed Z test blocks the frame write. ZTE = 0 gives a pass.
  Not done: two pixels at the same address one after the other (hazard), texture, the `o_unsup` outputs.

- **K46 gs_line in GHDL: the float steps of the CPU GS in integer logic** (2026-11-07). `gs_line.vhd` draws points and
  lines with IIP 0 and IIP 1. 6265 primitives, 37913 pixels, 0 errors. A second seed: 22265 primitives, 0 errors.
  8 mutations give FAIL. Rules of the CPU GS (`raster.cpp`):
  - A point is at (int)((X - OFX) / 16), the cast cuts toward zero. Thus -15 to +15 (in 1/16 pixel) give pixel 0.
  - A line has steps = (int)max(|dx|, |dy|). The end vertex gives no pixel. Steps 0 gives one pixel.
  - Each pixel is lround(x0 + (x1 - x0) x t) with t = i / steps in float. Gouraud is (int)(c0 + (c1 - c0) x t).
  - Float errors can put two samples on the same pixel. Then the CPU GS writes it two times (7 primitives).

  An exact rational rule differs from the CPU GS in about 0.05 % of the lines (all at a half pixel). Thus the unit
  repeats each float step with integers: round to nearest even at 24 bits after each operation (RN24). A serial divider
  makes 2^44 / steps once for each line (45 clocks). This shows that integer logic can be equal to the float steps of
  the CPU GS (PLAN O6). The library has no FMA instruction. A build with FMA changes the results at a half pixel.

  Pipeline version (2026-11-07): the result is the same (3 seeds, up to 136739 pixels, 0 errors). Width rules:
  - A shift by a power of two does not change RN24. The setup moves each difference to a top bit of 1.
  - t has 24 bits and an exponent. A tie in t cannot occur, because i / steps has less than 25 significant bits.
  - The products are 16 x 24 bits (position) and 8 x 24 bits (colour), one DSP48E2 each. The RN24 window of a
    product has only two positions. The low 10 bits of the sum are always 0.
  - The last RN24 and the integer step become the integer part plus a carry. A Python check of 2 million cases
    against the old formula gave 0 differences.

  15 stages for each pixel, 1 pixel for each clock. Latency to the first pixel: 21 clocks (was 9) for a point,
  68 clocks (was 53) for a long line. Vivado OOC: 1998 LUT, 6 DSP, WNS +1.533 at 4.0 ns, +0.449 at 2.5 ns (K43).
  Mutations: the test kills 9 of 15 of the list, the other 6 need new original texts (all killed by hand, one variant is
  equivalent). 7 new mutations of the width logic: 6 killed, 1 cannot occur (t never rounds up to 2^24).

- **K47 gs_pcrtc in GHDL** (2026-11-07). Display read-out: `gs_pcrtc.vhd` reads the frame buffer through `gs_addr`
  and gives one RGB pixel in each clock with start and end markers. `pcrtc_vectors` calls `ps2::gs::display` for 200
  random register sets and for frame 15 of 4 dumps. 204 frames, 1241725 pixels, 0 errors. 5 mutations give FAIL.
  Rules of `ps2::gs::display` (`gs.cpp`):
  - EN2 selects circuit 2, else EN1 selects circuit 1. Width = (DW + 1) / (MAGH + 1). Height = (DH + 1) / (MAGV + 1).
  - Interlace with FFMD = 1 reads line DBY + y / 2. For crt modes 0, 2, 3 the lines are limited to 240 (NTSC) or 288
    (PAL), two times that with interlace.
  - PSMCT16 gives the 5-bit value shifted up by 3, without a copy of the high bits. Alpha is always FF.
  - The CPU GS merges only one case: MMOD = 1, SLBG = 0, ALP = FF and the same MAGH and MAGV. Then circuit 1 replaces
    the pixels of circuit 2 at the offset ((DX1 - DX2) / MAGH, (DY1 - DY2) / MAGV).
  - The CPU GS has no alpha blend of the circuits, no BGCOLOR, no DX/DY offset and no MAG scaling. A real GS has them.

  Not done: `gs_addr` has 11-bit coordinates, the unit does not flag DBX + x above 2047. No stall on the read port.

  Stall input (2026-11-07): `i_ready` (default 1) holds the output pixel and its flags. The memory port cannot stop,
  thus the pixels in flight (up to 4) go into a FIFO of 8 entries. The unit issues a new pixel only when the FIFO
  holds 4 pixels or less. With `i_ready = 1` the pixel clocks are the same as before (4 more clocks for each frame in
  the setup).

  `gs_pcrtc_stall_tb` gives 204 frames, 1241725 pixels, 0 errors at 0, 30 and 70 % stall clocks. 8 stall
  mutations give FAIL. 5 mutations of the list survived also with the old unit: the vectors did not cover them.

  `pcrtc_vectors` now adds 56 directed frames at the end. They cover the widths 2047 to 2050 and a merge with and
  without MMOD. They also cover interlace with 576 to 578 lines and the NTSC and PAL line limits. Both testbenches:
  260 frames, 1332797 pixels, 0 errors. 4 of the 5 mutations give FAIL. `height_limit_2049` is equivalent: DH has 11
  bits, thus the height is never above 2048.

  Variable memory port (2026-11-08): with the generic `MEM_VAR = true` the unit reads through `o_rd_valid`,
  `i_rd_ready`, `i_rd_rvalid` and `i_rd_data`. These map 1:1 to a read client of `gs_memarb` (K57). A queue of
  `FIFO_DEPTH` requests follows `gs_addr`. A count of the pixels in work stops the counters at `FIFO_DEPTH`, thus all
  responses in flight fit. Full speed needs about `FIFO_DEPTH = L + 4` for a latency of L clocks (default 16 gives full
  speed up to L = 12). With `MEM_VAR = false` the clocks are the same as before.

  `gs_pcrtc_mem_tb`: 5 configurations
  with random request back pressure and latency 1 to 40, 204 frames, 0 errors. 9 new mutations give FAIL. Vivado OOC
  with `MEM_VAR = true` (copy with a changed default): WNS +0.994 at 4.0 ns, 818 LUT.

- **K48 Gouraud and Z of triangles: the float steps of the CPU GS in integer logic** (2026-11-07). The CPU GS computes
  inv = 1.0f / area, w0 = e0 x inv, w1 = e1 x inv and w2 = (1.0f - w0) - w1. Then colour = (a + (b - a) x w1) + (c - a) x w2
  in float and Z in double, with a rounding after each operation. The colour is cut to int, Z is clamped and cut to
  uint32. The library has no FMA instruction (objdump of `raster.cpp.o`, clang 18.1.3).
  - `tri_iip_model.cpp` repeats this with integers only (round to nearest even at 24 or 53 bits). 4 million random
    pixels against float code and 5.9 million pixels against the library: 0 differences.
  - `gs_tri_iip.vhd` uses the model in VHDL: 7316 triangles, 262718 pixels, 0 errors, also with back pressure.
    4 mutations give FAIL. The mutation "Z products without rounding" survives: it changes about 1 pixel in 1 million.
  - The first version had a limit of 180 pixels for the box. K48a removes it (float edge rule).
  - Cost estimate (not synthesized): about 16 DSP and 6000 LUT for one pixel in each clock, with 23 to 26 stages. The
    estimate also has a serial divider of about 50 clocks for each triangle. A fixed point design (as the real GS) needs a few hundred LUT.
  The first VHDL used wide integer products. K48b has the float data path for Vivado.

- **K48a Big triangles: the float edge function of the CPU GS** (2026-11-08). `raster.cpp` computes the area and the
  edge values in float: each product of two positions is rounded to 24 bits (RN24), then the difference. Above about
  4096 units (256 pixels) a product is not exact. RN24 is monotonic, thus only the case e = 0 changes: float gives 0
  where the exact value is small, and the tie rule decides. The area can also be 0 in float and not 0 exactly.
  - `gs_tri` and `gs_tri_iip` now repeat this rule (6 DSP products for each pixel, RN24, compare with the tie rule).
    The 180-pixel limit and `o_over` (always 0 now) are removed. Latency: `gs_tri` 11 clocks (was 8), `gs_tri_iip`
    71 (was 60). The weight grid of `gs_tri_iip` is 2^-57.

- **K48b gs_tri_iip: float data path for synthesis** (2026-11-08). `gs_tri_iip` has no wide integer now. A value is a
  sign, a mantissa (24 bits, Z 53 bits) and an exponent of 9 bits, without denormals, infinity or NaN.
  - `iipf_mul` takes the result bits from a window of two cases, because both mantissas have the top bit 1. `iipf_add`
    aligns with guard, round and sticky bits, adds, normalises and rounds. Both are in `gs_tri_iip.vhd`.
  - The area is the edge value e0 at vertex 0, thus it uses the same rounding as the pixels. The divider needs 26
    clocks (was 49). A 32-bit Z difference times a 24-bit weight has 56 bits: RN53 removes only 2 or 3 bits.
  - The pipeline does not stop: a credit counter and a FIFO of 64 pixels replace the stall. A valid bit gives a clock
    enable to each stage (GHDL about 13 times faster, about 1300 FF more).

- **K48c gs_tri_stq: float edge rule, no box limit** (2026-11-08, PLAN O7). `gs_tri_stq` had integer edge values. They
  were exact in float only for a box up to 180 pixels (flag 8 of `gs_core`). The unit now does the float steps of
  `raster.cpp` for the area and the edge values, the same rule as K48a.
  - A difference such as x1 - px is an integer in 1/16 pixel with a size of at most 17 bits. Its float is exact (a
    priority encoder and a shift, 3 register stages). 4 `fp32_mul` make the products (RN24), 2 `fp32_add` make e0 and
    e1 (RN24). The values are 16 and 256 times the values of the CPU GS. These factors are powers of two, thus each
    rounding and each sign of zero is the same. `inv` is 2^-8 times the inv of the CPU GS, thus w0 and w1 are equal.
  - The area is e0 at the position of vertex 0. In the clock after `i_start`, the pixel pipeline takes vertex 0. A tag
    bit goes with it through the 22 stages. The area goes into `fp32_div`. A counter of the setups in progress sets
    `o_ready` after the last setup. `fp32_from_int` is not used now (it was 2 units for the edge values and 1 for the
    area).
  - The first version had one flag "the next edge result is the area". In draw-vu1 (frame 15) `gs_core` gives a second
    `i_start` before the end of the setup. Then the second area went out as a pixel, and `gs_core` stopped with
    `tq_cnt` = -1 (nvc range check at 8972295 ns). A report in a copy of the final unit shows 120 starts during a setup
    from 8971225 ns to 11371185 ns. Up to 3 setups were in progress. The tag bit and the counter correct this.
  - `gs_tri_stq_tb` now gives an extra start pulse for about one triangle in four (1, 2, 25 or 46 clocks before the
    real start). The mutations `area_tag_ignored` and `ready_after_first_setup` show that the testbench finds it.
  - Latency 105 clocks (was 91), setup about 57 clocks (was about 43). `TQ_DEPTH` 128 still gives one pixel in each
    clock. The first pixel of `gs_tri_iip` comes 101 clocks after the start, thus the longer setup does not stop it.
  - `mut/gs_tri_stq.mut` has 41 mutations. 22 are new for the edge path, the area and the setup. 7 old mutations of the
    removed integer path are deleted. Result: 41 of 41 KILLED (`hdl-mutate.sh gs_tri_stq`, nvc, 620 s with 1 job). The
    vectors of the mutation run are the old and the big vectors in one file (`tri_stq_mut_vectors.txt`).
  - 3 mutations survived with a first set of big vectors without pixels at the other end of the range. Survivors: the
    size of a difference in x or in y cut to 16 bits. Also the float of a size without bits 16 and 17. The final big
    vectors kill them.
  - Note: `gs_core` gives only pixels in the triangle. Then a difference has at most 65535 units (16 bits). The unit
    keeps 17 bits, because its interface allows all pixel positions 0 to 2047.
    The comment of the list gives the equivalent mutations. They are the power of two of the float of a difference and bit 17 of
    the size. Also the area 0 and r_q in the FST mode.

- **K49 gs_xcopy in GHDL** (2026-11-07). Copy local to local (TRXDIR 2) and readback local to host (TRXDIR 1).
  3850 transfers (2905 copies, 943 readbacks), 0 errors with GAP 0 and GAP 20. 6 mutations give FAIL.
  Rules of the CPU GS (`gs.cpp`):
  - The copy reads all source pixels first, then it writes. Thus an overlap does not depend on the pixel order.
  - DIR bit 0 turns x, DIR bit 1 turns y. Source and destination wrap at 2048. The formats can be different.
  - A copy with RRW = 0 or RRH = 0 does nothing. A readback with RRW = 0 or RRH = 0 gives one pixel.
  - The readback packs the pixels without gaps, low bits first (4 bits: bits 3..0 first, 24 bits: 3 bytes).
  - If a readback call ends in the last PSMCT24 pixel, the CPU GS loses the remaining bytes. The unit sends the pixel.
  The unit copies in blocks of 4096 pixels. A larger copy with an overlap between the blocks can differ from the CPU
  GS. The generator does not use these cases (66). The unit has no error output for them.

- **K54 gs_gifdma: GIF data from a ring buffer in DDR** (2026-11-07, `make sim`). The software writes the GIF
  quadwords into a ring buffer and sets a write pointer. `gs_gifdma.vhd` reads the ring with AXI4 INCR bursts of 128
  bits and gives the quadwords to `gif_unpack` with valid and ready. It moves the read pointer `o_rd_ptr` for each
  quadword that the next unit takes.
  - A burst stops at the ring end, at a 4 KiB boundary and at the write pointer. The unit starts a burst only when the
    FIFO has space for all its beats (credits). Thus RREADY is always 1 and back pressure loses no data.
  - The ring is empty when the two pointers are equal. The software must keep one quadword free.
  - An RRESP error sets `o_error`. The unit discards that beat and the later beats and starts no new burst.
    `i_enable = 0` stops the transfer, empties the FIFO and sets the read pointer to 0.
  - The stream has no path number. The path for `gif_unpack` comes from the software or a wrapper.
  - Limits: the memory model gives one burst at a time, so two open bursts are not tested.
  - Burst pipeline (2026-11-08). The burst length comes from 3 register stages. Stage A has the distances and the
    address, B the limits in quadwords. Stage C has the minimum with the credits and BURST_LEN. A burst starts from the
    registers of stage C, thus 4 clocks after the burst before at the earliest.
  - The unit reads `i_wr_ptr` up to 3 clocks before a burst. An
    old value is a safe limit, because the software only adds data.
  - The unit test checks in each clock that no burst starts while `i_enable` was 0 in the clock before. An abort
    sweep sets `i_enable` to 0 at 16 offsets after an address handshake, with 3 values of back pressure. 62
    mutations FAIL, `issue_without_enable` too.

- **K56 fp32 units: float steps for synthesis** (2026-11-07). `fp32_add` (with `i_sub`), `fp32_mul`, `fp32_div`,
  `fp32_from_int` and `fp32_to_int` (cut or floor) are pipelines with 1 operation for each clock and a fixed latency.
  The latencies are 10, 9, 33, 5 and 4 clocks (constants in `fp32_pkg`). Round to nearest even only. Denormal values are exact.
  - NaN rule of x86: the first NaN operand comes out with the quiet bit set. An invalid operation gives 0xFFC00000.
    A value out of the int32 range gives 0x80000000.
  - `fp32_vectors` uses inline assembler (addss, subss, mulss, divss, cvtsi2ss, cvttss2si, floorf). The mix has
    random bits, cancellation, half-way cases, denormal values, GS values and all pairs of 61 edge values.
  - GHDL (mcode) grows by about 3 MB/s in this testbench. Thus `make sim` uses 20000 vectors for each operation.

- **K79 CLUT after CSR RESET, GIF unpack reset, memory clear** (2026-11-08, hwgap agent, `gs_top_core_tb` parts E7 to E9,
  `gs_regs_tb` part 15, host test of `gsfpga`). Simulation only.
  - CPU GS (`runtime/src/gs/gs.cpp`): `soft_reset` (CSR bit 9) sets `g_state` to zero, but it keeps the CLUT buffer
    (`clut[512]`). `load_clut` keeps CBP0 and CBP1 in static variables. No reset changes them. `render_reset`
    (the full GS reset) sets `g_state` with the CLUT and `g_memory` to zero.
  - `gs_core`: the CLUT RAM of `gs_clut` has no reset, thus the CLUT content stays after CSR RESET. E7: 32 of 32 pixels have the old CLUT.
    The reset clears the valid bits of CBP0 and CBP1. Thus a CLD 4 or CLD 5 with the old CBP loads the CLUT again.
  - The CPU GS skips this load. The result is the same if the CLUT memory did not change. E7: CLD 4 with the old CBP after the reset loads the new CLUT B, the CPU GS keeps CLUT A.
  - Difference at the full GS reset: the CPU GS sets the CLUT buffer and the GS memory to zero. The FPGA GS has no
    reset of the CLUT RAM. MEM_CTRL CLEAR sets the GS memory to zero.
  - GIF_CTRL bit 1 UNPACK_RESET (pulse, reads 0) resets the GIF unpack state of `gs_core` (port `i_gif_reset`,
    no port change) and of `gs_events`. The drawing registers, vertex 0, the ring and the ENABLE bit stay.
    The CPU GS does the same with `gif::render_reset` (queue `kGifReset`). In the pulse clock `gs_top` sets valid
    and ready of the core to '0', because `gif_unpack` gives the reset priority over a quadword.
  - CSR RESET in `gs_top` also resets the GIF unpack state (`core_rst`). The CPU GS `soft_reset` does not do this.
    This difference was there before (E4).
  - MEM_CTRL bit 1 CLEAR (pulse) starts the clear engine in `gs_top`. The engine writes zero to all 2^20 words through
    client 3 of `gs_memarb` (full words, write-validate in `gs_mem`). MEM_STATUS bit 3 CLEAR_BUSY, bit 4 CLEAR_DONE
    (sticky, write-1-to-clear, the done pulse wins in the clock of the clear). A start pulse while busy has no
    effect. The host port is blocked while busy.
  - Time in simulation: about 1437240 clocks for 2^20 words
    (1.37 clocks for each word, `axi_mem_model` seed 1). At 200 MHz this is about 7.2 ms.
    The time on the board is not measured.
  - `gsfpga_mem_clear` waits for GIF idle and for CLEAR_BUSY 0, clears CLEAR_DONE, starts the clear and polls
    CLEAR_DONE. The zeros are in the cache, thus `gsfpga_mem_flush` is necessary before the CPU reads the DDR.
    `gsfpga_gif_unpack_reset` waits for GIF idle and keeps ENABLE. `gsfpga_reset` also clears CLEAR_DONE.
  - `gs-regs-check.sh` now also compares the bit defines: each `C_BIT_<name>` of `gs_regs.vhd` must be
    `GS_REGS_<name> (1u << n)` in `gs_regs.h` (4 bits). Negative tests: a wrong header bit, a missing define and
    a wrong VHDL bit give exit code 1.

- **K116 The box scan of the triangles cost 35 % of the GS clocks** (2026-11-11, PLAN_PERFORMANCE S0 and S1, host, simulation, board).
  - Host: `PS2_GS_PIXSTAT=1 PS2_GS_PIXSTAT_WIN=230,240 ps2gsreplay gow2.gsd --stats` gives the box positions of the triangles.
    Frames 231 to 240: 160.84 M box positions for 55.94 M triangle pixels. Bilinear triangles: 33.9 % of the box is inside.
  - `gs_tri_iip` and `gs_tri` test one box position in each clock. A position outside the triangle uses one clock. No counter showed it.
  - Fix: `gs_tri_cov` tests 8 positions in each clock (48 DSP48 units, the RN24 stages of `gs_tri_iip`) and gives only the pixels.
    `gs_tri_iip` with COV = true takes the positions. Build value `GS_TRI_COV=1`. OOC: 5655 LUTs, 319 MHz.
  - Error in the first version: the valid bit had one stage more than the data (pixels missing in `gs_tri_iip_tb`). The testbench found it.
  - With TRI_COV the counter 6 of `gs_core` counts the clocks of `gs_tri_iip` without a position (2.74 M), not the write stall.
  - Rule: count the scan positions of a rasterizer, not only its pixels. Find a limit with a host count before the HDL work.

- **K124 A tile of 4 x 2 pixels is 8 words in sequence** (2026-11-11, PLAN_PERFORMANCE, simulation, route, board). It is one row in each bank of the store.
  - Formats with 32-bit words: the words 0 to 7 of a GS column are the pixels x 0 to 3 of two lines. Word k is the pixel
    (dx, dy) with k = 4 * (dx / 2) + 2 * dy + (dx mod 2). `gs_pstore` has 2 words in a row and 4 banks. Thus a tile is one row in each bank.
  - `gs_tile` draws a SPRITE without texture in tiles with 8 `gs_pixel` units (`GS_TILE=1`). The tile lane of `gs_pcache` reads or writes a tile in one clock.
  - The use of the same unit (`gs_pixel`) for each pixel gives the same result as the pixel path. Only the memory access and the order change.
    A sprite draws each pixel one time. Thus the order of the tiles has no effect, if the frame words and the Z words are different words.
  - The tile lane has no write history. `gs_tile` waits until no write is in `gs_pcache` and in the arbiter (`o_tl_quiet`) before the first read and before the end.
  - Reject rules of `gs_tile`: rectangle wider than the buffer. Page range of the frame touches the page range of the Z buffer. More than 255 pages.
  - Test rule: a simulation set that runs while the sources change gives a wrong result. Do not edit HDL files during `make sim`.
  - Signal names: `gs_core` uses the prefix `ti_` for `gs_tri_iip`. The tile signals have the prefix `tle_`.

- **K125 Integer planes replace the fp32 units of the triangle attributes** (2026-11-11, PLAN_PERFORMANCE, simulation, route, board).
  - Each attribute is a plane: value = O + (x − minx) · DX + (y − miny) · DY. One reciprocal of the area gives DX and DY of all planes.
  - The model comes first: the CPU GS of the fork with `PS2_GS_TRI_FIXED=1` has the same word widths as `gs_tri_dda`. The coverage stays the float edge rule.
  - The gain was half of the estimate, because many triangles have an empty box. Count the primitives with pixels before an estimate of the setup time.
  - A plane value does not depend on the scan order. Thus a tile stage or a diagonal order can use the same planes (K126).

## 10. GS memory

- **K50 gs_mem: GS memory in DDR with a cache, in GHDL** (2026-11-07). `gs_mem.vhd` has a word port for the GS units
  and a 128-bit AXI4 master. Cache: 4 ways, 64 sets of 256-byte lines (one GS block), 64 KiB, write-back, pseudo LRU,
  a hash in the set index. A flush writes all dirty lines back. The testbench compares each read and, after the flush,
  all 4 MiB with a reference array.

  PASS for 3 configurations. 6 mutations give FAIL (one first survived, then a
  hazard test was added).
  The latency of the AXI model is random (0 to 40 clocks). It is not DDR timing. A miss costs about 32 clocks in the
  simulation. On the board a miss costs the DDR latency (estimate 100 to 200 ns, not measured).

  Second version (2026-11-07), the ports are the same:
  - `o_ready` comes from a register. A skid buffer of one entry takes a request that arrives during a miss.
  - Write-validate: each line has a valid bit for each 32-bit word. A write miss with a full word takes the line
    without a DDR read. A read of an invalid word, or a part write to it, reads the line and keeps the valid words.
    The write-back of a part-valid line sets WSTRB only for the valid words.
  - Victim buffer of one line: a dirty victim goes into the buffer in 16 clocks, then the buffer writes it in the
    background. The read of the new line starts at the same time. A read of a line in the buffer waits for B.
  - 7 configurations PASS. New tests: victim in flight, sparse words, flush after a request, requests during a flush.
    14 of 16 mutations give FAIL. Two survive and are equivalent by argument. One is the fill gate (an AXI slave cannot
    give beat k before the copy reads it). The other is a mask forward of the victim (pseudo LRU never selects the way
    of the last hit).
  - Limits: the copy of a dirty victim stops the client for 16 clocks (one read port). No bypass from the buffer. Not
    synthesized: the mask RAMs and the buffer can become LUTRAM or BRAM.

  `axi_mem_model.vhd` has a new generic `W_DELAY` (default 0) and an output with the count of strobe bytes. The
  testbenches of `gs_gifdma` and `gs_fbout` give PASS with the new model.
  Third version (2026-11-08), the ports are the same. The change is for timing (K43):
  - The tag compare is one clock before stage 1. The registers `lk_thit`, `lk_way` and `lk_set` hold the result. In
    IDLE the compare is for the next request, in the other states it repeats for stage 1.
  - The select signals of the forwards (`fm1`, `fm2`, `fe1`, `fe2`) come from registers of the clock before. The hit
    result drives only a few flags. A hit updates the pseudo LRU and the dirty bit one clock later (in IDLE).
  - A miss uses two clocks more (`MISS_W`, `MISS_S`). The flush scan uses two clocks for each line.
  - A read hit still gives `o_rvalid` after 2 clocks, one hit in each clock. Without AXI latency the sprite fill
    goes from 1.06 to 1.09 clocks for each access. The frame mix goes from 1.31 to 1.33.

- **K57 gs_memarb: GS clients on the one port of gs_mem** (2026-11-07). `gs_memarb.vhd` connects N clients (flat
  vectors, client 0 has the highest priority) to the word port of `gs_mem`. Proposed clients: 0 display, 1 write port
  of `gs_core`, 2 read port of `gs_core`, 3 host.
  - One grant for each clock into one stage register. Thus the order at `gs_mem` is the order of the handshakes. A tag
    FIFO gives each response to its client. A client that waits `STARVE_LIMIT` clocks gets the highest priority.
  - A flush waits until no read is in flight. All outputs to `gs_mem` come from registers. A hit takes 4 clocks from
    the handshake to the response.
  - Rules for the clients: `gs_core` starts a read of a word only after the write handshake of each earlier write to
    that word. `i_valid` must not depend on `o_ready` of the same client (a loop). `gs_pcrtc` reads with a fixed
    latency of 1 and cannot wait: it needs a line buffer that a read engine fills through client 0.
  - `o_err` is sticky. A pulse on `i_err_clr` clears it (2026-11-08). A response without a read in the clock of the
    pulse wins. `gs_mem` has the same input for `o_axi_err`. Both ports have the default value '0'.

- **K90 GS memory on chip: page cache `gs_pcache`** (2026-11-08, onchip agent, PLAN M9b, simulation and OOC implementation).
  Board 2026-11-08: 841 ms for each frame, frames identical, PLAN M9b.
  - Interface: the same ports as `gs_mem` (`gs_top` generic `MEM_ONCHIP`, default false). Hit latency 2 + RD_PIPE
    clocks (3), one request in each clock. Writes are read-modify-writes. A write history of RD_PIPE + 2 entries
    patches the reads, thus no stall for a read after a write or for PSMT4 nibble writes. The host read path does not
    change: `MEM_CTRL FLUSH` writes all dirty pages, then the DDR region holds the full GS memory.
  - `gs_pstore`: NB banks (bank = word address bits log2(NB) downto 1). Vivado 2025.2 infers URAM288 from a signal
    array with `ram_style "ultra"` and 2 lane write enables. Each bank with NB = 4 has a cascade of 24 URAM. The BRAM part
    (64 frames, 512 KiB) gives 112 RAMB36 and 8 RAMB18: Vivado packs the 64-bit rows into 9-bit primitives.
  - Homebrew and random dumps, warm: graph 402942 against 523590 clocks (-23 %), random seed 1 1023944 against
    1248542 (-18 %), random seed 3 457580 against 752645 (-39 %). Cold, the on-chip memory waits more than `gs_mem`
    for a dump with one frame. Each first access reads a page of 8 KiB, also for a page that the core only writes.
    `gs_mem` takes a full-word write without a read.
  - Test rules: the flush monitor of a testbench must count a pulse during a flush (one more done pulse). Else a
    mutation of the second flush survives. A DDR model writes the data before the write response, thus a check "no
    AXI burst open at `o_flush_done`" is necessary. `b_pend = 0` in `o_idle` is redundant (S_MAP and S_FWAITB wait for
    all responses), its mutation is equivalent. `make mutate`: `gs_pcache` 27 of 27, `gs_top` 42 of 42 KILLED.
  - `gs_top_tb` phase E2 reads a second page for the new read error (address 0xFA000): `gs_pcache` holds the whole
    page of the first reads.

- **K92 Precise overlap rule of `gs_core`** (2026-11-08, ovl agent, PLAN M9a, simulation and OOC implementation,
  board 2026-11-08, see below).
  - The rule compares pages of 8 KiB modulo 512. Texture pages: rows and columns after the wrap of `gs_tex`. A
    SPRITE with FST has the range floor(min/16) - b to floor(max/16) + b (b = 1 for bilinear). Other primitives
    use the full range of the wrap mode.
  - Frame pages: the scissor rectangle, only if FBMSK does not block all bits
    of the format. Z pages: the scissor rectangle, only if ZTE = 1 and ZMSK = 0. Header of `gs_core.vhd`.
  - Proof: `gs_pixel` writes only in the scissor rectangle. The page of a pixel or a texel increases with x and y.
    U and V of a sprite are in the range of the two vertices (CPU GS `sprite()`, `gs_sprite_uv` is bit exact).
    Bilinear adds one column and one row. CLAMP and REGION_CLAMP are monotonic, REGION_REPEAT gives MAX to
    (MIN or MAX). The test modulo 512 is never 0 for two ranges with a common page.
  - The old rule had holes: no wrap at 4 MiB, scissor X above FBW * 64, TW above TBW * 64, REGION modes above 2^TH.
    Directed cases of `core_random` (FEATURES 64) fail on the old core and pass on the new core.
  - Counters of `gs_core` (`i_perf_sel`, `o_perf`, 12 counters). A read of a counter through AXI4-Lite needs no
    write before it: an AXI write and a later read have no fixed order.
  - Registers: `gs_regs` PERF_CORE 0x080 to 0x0BC and MEM_ACCESS, MEM_MISS, MEM_WB, MEM_FILL 0x0C0 to 0x0CC.
    `gsfpga_play --times` shows the differences. `gs_regs_tb` PASS (5230 checks), `gs-regs-check` PASS.
  - Simulation of the agent (copy of the repo): `make sim` 106 PASS, 0 FAIL, the rest not evaluated (assumed PASS). Overlap
    loop 24 of 24 PASS (FEATURES 64, 81, 113, seeds 1 and 2, PSM 00, 01, 02, 0A). GoW2 windows, clocks of phase 1:
    w2 1710431 (no change), w5 17105882 to 11371052, w7 12357673 to 10655420, memory dumps equal to the old runs.
  - `make mutate` gs_core_ovl: FAIL, 21 of 26 KILLED, 5 SURVIVED (PLAN O20). The survivors `no_wrap_at_4_mib`,
    `fbmsk_ct32_one_bit_ignored`, `v_range_from_vertex_order` and `texture_start_page_offset_ignored` show gaps of
    the directed cases. `texel_path_starts_one_clock_early` is not explained (possibly equivalent). For these 5
    points only the proof of the rule gives confidence, no simulation.
  - The counters are 32 bits wide (21 s at 200 MHz). Use a difference of two short runs.

- **K95 Word scoreboard of `gs_core` for the overlap mode** (2026-11-08, sb agent, PLAN M9d, simulation and OOC
  implementation). Board 2026-11-08: 299.58 ms for each frame, PLAN M9d.
  - Before M9d the overlap mode (K92) kept one item in the texel path, and each texel read waited until the pixel
    path was empty. In GoW2 the rest of the overlap is real (texture = frame). But a texel word almost never has a
    write in flight. w5 reads the alpha byte of the own word (PSMT8H, FBMSK 0x00FFFFFF). w7 reads rows that the
    sprite wrote long before.
  - The scoreboard has SB_N = 32 entries in the order of the items. S0 gives each item an entry with the frame word
    address and the Z word address of its pixel (two own `gs_addr` units). The last texel read of the item arms the
    entry. The entry is free when the write port took all writes of the pixel. The mark is the count of writes into
    the result FIFO up to the pixel. It is compared with the handshakes of the write port, modulo 256.
  - A texel read waits while its word is the frame word or the Z word of an armed entry. The check uses registers
    (state of the clock before). Thus a texel read takes 2 clocks or more in this mode. S0 waits if all entries are
    used.
  - Proof (header of `gs_core.vhd`, scratch `sb/NOTES.md`): each earlier pixel with a write in flight has an armed
    entry in the scoreboard. This follows from the S0 order, and an entry is free only after the handshakes. The addresses are the write
    addresses (same `gs_addr`, same x, y and registers). The check sees an entry at the latest one clock after the
    last read of its item. A later pixel cannot write before the read (its write needs its own texel reads, AQ
    order). Thus each texel read sees exactly the writes of the earlier pixels, as the CPU GS.
  - The compare is for the whole word. Thus byte writes (PSMT8H, FBMSK), nibble writes (PSMT4HL, PSMT4HH) and the
    16-bit formats (two pixels in one word) need no special rule. A page or block compare does not remove w5 (the
    block of the pixel always has writes in flight).
  - Contract with a texture cache (M9c): the check is at the decision of the cache (hit, fill or direct read). The
    arm is when the quad leaves the decision stage. A line with a write handshake becomes invalid (snoop) before the
    entry is free. Then a hit gives the current word, and a fill in the overlap mode is also correct.
  - Tests: `core_random` FEATURES bit 7 gives 31 directed cases. They have shifts of 0 to 40 pixels, the row above,
    bilinear at half texels, blend and FBMSK. They also have Z as texture with Z write, triangles, PSMT8H, PSMT4HL and
    PSMT4HH with CLUT. A core
    without the hit check fails in all 4 formats.
    Results: 31 directed cases PASS in 4 of 4 formats, the loop `CORE_SB_RUNS` 13 of 13 PASS, the 26 cases of K92 PASS.

- **K100 Texel read priority, line fills with overlap, and a second read lane for Z** (2026-11-09, PLAN M9g, board and short simulation).
  - Cause of the texture cache wait: a fill read 16 words with the priority below the pixel reads. The cache holds all quads during a fill. In the overlap mode each miss read 4 words one by one.
  - Fix 1: texel reads have priority above pixel reads, and the overlap mode uses line fills. The word scoreboard and the snoop poison keep the order of the CPU GS.
  - Fix 2: `gs_pcache` has a second read lane. `gs_core` asks for the Z word on it in the clock of the frame read. Thus a pixel needs one clock of the read port and not two.
  - Rule: the frame word and the Z word of a pixel have the same low address bits. Thus the bank of `gs_pstore` uses the low row bits XOR a fold of the page number.
  - Rule: a fill beat must wait for the write-back read of all beats of the same sub-row group (`NB / 2` beats). The old and the new page can have different folds. `gs_pcache_tb` found this error with `NB = 4` (the default of the test is `NB = 2`, thus test with `NB = 4` too).
  - Rule: run `gs_top_core_tb` with `MEM_ONCHIP = true` for a performance study. The default is the 64 KiB cache `gs_mem`, which has other memory waits than the board.

- **K101 Write lane of the page cache** (2026-11-09, PLAN M9h, board and short simulation).
  - `gs_pcache` takes a core write on a lane if the client port uses an other bank. The page must also be the page of the clock before. The read lane gives way to the write lane in the same bank.
  - Rule: `o_w1_ready` must not depend on the arbiter. The port `i_addr` of `gs_pcache` comes from the stage register of `gs_memarb`, thus there is no combinational loop.
  - Rule: the patch of each read and each merge compares with both write histories. The history entries of the same age are in different banks, thus they are never the same word.
  - Timing: the first two builds failed (WNS -0.008 ns and -0.049 ns). The fix: `wb_rd_go` is a register (it counts the read of the current clock), and `rd2_take` uses a registered flag of the transfer FIFO. Result +0.009 ns. The result of a build changes with small source changes, thus check each build.
  - The testbench function `rnd_slv` of `gs_pcache_tb` returned only zeros. The new test T11 uses a real xorshift generator.

- **K104 gs_pstore: real byte enables need the byte-write template of Vivado** (2026-11-11, M10 build).
  - With `gs_pcache` all byte enables were constant 1. `gs_quad_path` gives real byte enables.
  - The nested write pattern (lane enable, then byte enable in a loop) gave Synth 8-3391: no URAM and no BRAM inferred.
  - Rule: make an OOC synthesis of a memory unit after a change of its write pattern.

- **K117 Only 80 of 762 overlap primitives have a true order between their pixels** (2026-11-11, PLAN_PERFORMANCE, host, simulation).
  - Host: `PS2_GS_OVLSTAT=1 PS2_GS_PIXSTAT_WIN=230,240 ps2gsreplay gow2.gsd --stats` gives a table of the textured primitives.
    A conflict is a texel read of a word that an earlier pixel of the same primitive wrote. The key has a model of the page rule.
  - Rule: a loop at distance 1 has the full pipeline depth as its cost. Only a shorter loop helps, not more entries or lanes.
    The float filter keeps the loop at about 35 clocks. A loop of a few clocks needs fixed point arithmetic (class R).

- **K118 A line lane on the free banks fills the texture cache in one request** (2026-11-11, PLAN_PERFORMANCE, simulation, board).
  - Before: a fill of `gs_texc` used 16 word reads on the read port of the core. They had priority above the pixel reads.
  - `gs_pcache` (generic LINE, needs NB = 4): the line lane reads the 8 rows of a line. It reads one row from each bank without a request in this clock.
    Each write uses the read port of its bank (read-modify-write). Thus a lane that needs all 4 banks in one clock starves in a write stream.
  - Order: the lane reads no row while a write into the line is in the write pipeline. Each pipeline stage has a registered compare with the line address.
    A write after the line request poisons the fill in `gs_texc`. The lane has no patch with the write history (too many comparators).
  - A page that is not on chip gives `o_ln_miss`. `gs_core` (TEX_LINE) then reads one word through the read port and asks again.
  - Timing: the store address of the lane needs registers (first build: −0.128 ns from the line address to the URAM address).
  - `gs_core_tb`: with TRI_COV the counter 6 is not a stall counter, and with TEX_LINE a fill is not 16 reads. The testbench checks know this now.

- **K120 A second write lane gives its gain through the lane split, not through two words in one clock** (2026-11-11, PLAN_PERFORMANCE, simulation, board).
  - Design: `gs_pcache` has the write lanes w1 (frame words, IMAGE words) and w2 (Z words). `gs_core` (DUAL_WR) gives a frame word
    and the Z word of another address in one clock. Build value `GS_DUAL_WR=1`.
  - The estimate of 41 M clocks was wrong. The window has 66 M write words for about 78 M pixels.
    Count the write words of the window in the CPU GS before an estimate for the write port.
  - Each lane needs its own page register. One register for the two lanes sees frame and Z addresses in turn and is never ready.
  - Timing: WNS −0.167 ns without phys_opt, −0.133 ns with `GS_PHYS_OPT=1`. The paths go to the BRAM and URAM addresses of `gs_pcache`.

## 11. GS texture path

- **K41 gs_clut in GHDL** (2026-11-07). CLUT load after TEX0 and TEX2 writes. `clut_vectors` writes random values into
  the 512 CLUT slots before each write and sees the loaded slots. A second model of the rules agrees with the CPU GS.

  4000 writes (3224 loads), 0 errors with memory latency 1, 2, 3 and 5. 20 of 21 mutations give FAIL. The one that
  survives (CSM1 with width 2) is equivalent: CSM1 reads only page 0.

  Rules of the CPU GS (`gs.cpp`):
  - TEX0 loads. TEX2 merges with the mask FFFFFFE0 03F00000 and loads. TEXCLUT has an effect only at the next load.
  - CLD 0 and CLD 6, 7 do not load. CLD 1 loads. CLD 2, 3 load and set CBP0, CBP1. CLD 4, 5 load only if CBP0, CBP1
    is not equal to CBP, then they set it. CBP0 and CBP1 start invalid, and no reset clears them.
  - PSMT8 and PSMT8H load 256 entries. All other formats load 16 entries.
  - CSM1 with 256 entries swaps bits 3 and 4 of the index. CSM2 uses COU x 16, COV and CBW of TEXCLUT.
  - CPSM values other than CT32, CT24, CT16 and CT16S read a 32-bit word.
  The buffer has 512 words of 32 bits as the CPU GS. The layout of the real GS (1 KiB, two halves) is not done.

- **K42 gs_tex in GHDL** (2026-11-07). Texture coordinate (FST and STQ), the four wrap modes of CLAMP and the texel
  address for all 13 formats. `tex_vectors` draws textured 1x1 sprites (decal, nearest) on a pattern texture and decodes
  the texel coordinate from the frame pixel. 146360 vectors, 0 errors for 2 seeds. 15 mutations give FAIL. Latency
  3 clocks, one sample in each clock.

  Rules of the CPU GS (`raster.cpp`):
  - FST: integer part of U / 16. STQ: floor(S / Q x 2^TW) in float32, Q = 0 gives Q = 1.
  - TW and TH above 10 are 10.
  - REPEAT keeps the low bits, CLAMP limits to 0 to size - 1. REGION_CLAMP limits to MIN and MAX. REGION_REPEAT is
    (v and MIN) or MAX.
  - REGION_CLAMP with MIN above MAX is not defined in C++ (`std::clamp`). The library gives MAX. Not tested.
  The CPU GS interpolates S, T, Q and U, V across a primitive in float (see PLAN O6). The unit takes one coordinate.
  Not done: texel read, TEXA, TFX colour function, bilinear filter, MIP levels.

- **K45 gs_texfn in GHDL** (2026-11-07). Texel decode for all texture formats, CLUT entry, TEXA and TFX (MODULATE,
  DECAL, HIGHLIGHT, HIGHLIGHT2). `texfn_vectors` draws textured 1x1 sprites with real CLUT loads. 40000 vectors and a
  second seed with 60000 vectors, 0 errors. 14 of 15 mutations give FAIL. The one that survives (T8H index) is
  equivalent.

  Latency 4 clocks, one texel in each clock. The unit gives the CLUT index to `gs_clut` and takes the entry
  back after 1 clock. Rules of the CPU GS (`raster.cpp`, `gs.cpp`):
  - CT24: alpha is 0 if AEM = 1 and RGB = 0, else TA0. 16-bit: bit 15 gives TA1, else the same AEM rule with TA0.
  - CLUT with CPSM 0 or 1 uses the entry as it is. Thus CPSM 1 gives the alpha of the entry, not TA0.
  - MODULATE: (T x V) >> 7, clamped to 255. HIGHLIGHT adds the vertex alpha. TCC = 0 gives the vertex alpha.
  - The CPU GS also reads Z formats and unknown PSM values as a texture. A real GS does not.

- **K51 gs_texture: the texture chain in GHDL** (2026-11-07). `gs_texture.vhd` connects `gs_tex`, `gs_clut` and
  `gs_texfn` with one register bus and one memory read port. 32020 samples with 4422 CLUT loads, 0 errors. Memory
  latency 1, 2, 3 and 5: PASS. 10 mutations give FAIL, 2 are equivalent. Latency: memory latency + 7 clocks.

  A TEX0 or TEX2 write waits until the pipeline is empty, then the CLUT loads. During the load, the unit takes no sample.

- **K52 gs_sprite_uv: texture coordinates of a sprite** (2026-11-07). The CPU GS (`raster.cpp`, `sprite()`) computes
  tx = (x - x0) / dx for each pixel in float. Then s = a.s + (b.s - a.s) x tx in float, the same for t. The origin is
  the vertex, not the first pixel. Only Q of the second vertex counts. FST gives u = s / 16.

  STQ gives u = s / q x 2^TW (q = 0 gives 1). The library has no FMA instruction. `gs_sprite_uv.vhd` repeats these
  float steps in integer logic and gives the coordinate to `gs_tex`.

  250 sprites, 155052 pixels, 0 errors. Second seed: 157346 pixels, 0 errors. 7 mutations give
  FAIL. Vivado OOC: 5883 LUT, 6 BRAM tiles, WNS +1.206 at 4.0 ns (K43).

  Second version (2026-11-08, K43): the unit makes two tables and reads them. The fp32 units give the float steps.
  s depends only on x and t only on y, q is one value for the sprite. The unit needs about 20 clocks of setup and 61
  (FST) or 90 (STQ) clocks of latency. Then it fills one entry in each clock for each x and each y.

  4 seeds with 314 sprites each: 0 errors. 34 mutations are KILLED. Denormal values are real values now. An extent
  of 0 gives no pixel.

- **K63 Bilinear texture filter** (2026-11-08, `gs_texture_tb`, `gs_texlin_tb`, `gs_texlin_addr_tb`). The CPU GS
  (`raster.cpp`, `sample`) filters if TEX1 bit 5 (MMAG) is 1. It does not read MMIN, LCM, MXL, L or K (no MIP map).
  - The CPU GS subtracts 0.5f from u and v and reads 4 texels. Wrap, CLUT and TEXA come before the filter, TFX after.
  - Each channel: top = a + (b - a) * fx, bottom = c + (d - c) * fx, out = (int) clamp(top + (bottom - top) * fy +
    0.5f). The library has no FMA instruction (objdump).
  - `gs_texlin_addr` gives the 4 addresses and the fractions in 4 clocks. fx is always a multiple of 2^-24, and 1.0 is
    possible. `gs_texlin` mixes the texels with `fp32_mul` and `fp32_add` (K56), latency 55 clocks.
  - `gs_texture` (generic `LINEAR`, default false) joins both with a second `gs_texfn` for TFX. Rate: 1 pixel in 4
    clocks (4 reads). Latency: L + 82 clocks. The nearest path does not change (L + 7, 1 sample in each clock).
    Replaced: the QUAD mode (K99) gives 1 sample in each clock, the compact filter (TEX_COMPACT) has 20 clocks.
  - FST needs the float values of s and t (port `i_fstf`), not the integer. Change the filter mode only when the unit is
    empty (`o_mix` shows an error).

- **K94 Texture cache with a quad port `gs_texc`** (2026-11-08, texc agent, PLAN M9c, simulation and OOC synthesis).
  Board 2026-11-08: 250.49 ms for each frame, PLAN M9c.
  - `gs_texc` is between the texel address units and the read port of `gs_core`. It takes one quad of 4 word addresses
    in each clock. It gives the 4 words in one clock. It has 32 sets of 4 lines of 16 words and 4 copies of the data.
  - The cache keeps memory words. The address units and `gs_texture` do the swizzle, the wrap, the CLUT and CSM.
  - A miss reads one line through the read port of the core. In the overlap mode a miss reads only the words of the
    quad and fills no line. CLUT loads do not use the cache.
  - Each write into the GS memory reaches the cache. The write handshake of the core makes its line invalid. Each
    write of client 3 of `gs_top` (host port, memory clear) makes all lines invalid (`i_tc_inval`).
  - A write into the line of a fill stops the valid bit of that line. In the clock after a write, S1 does not hit
    the line of the write (forwarding).
  - A new writer of the GS memory must use the write port of the core or `i_tc_inval`. TRXDIR 1 and 2 are not in the
    core now.
  - The word scoreboard (K95) gives `i_go`. The snoop makes a line invalid before the entry of the write is free.

- **K99 Bilinear path with one sample in each clock and the next limits** (2026-11-08, PLAN M9f, board and short simulation).
  - The bilinear path took 4 clocks for each sample. The new path uses `gs_texlin_q`, 4 texel decoders, 4 CLUT copies and one more float adder.
  - Rule: `gs_texlin_addr` used one adder for u and v. One sample in each clock needs an adder for each coordinate.
  - Rule: read the timing result of the project `zcu106_hdmi_gs`, or find `Timing 38-282` in the build log. The report below `zcu106_hdmi` is from an other build.

- **K110 Overlap mode: a pixel write made the texture line invalid** (2026-11-11, M10b to M10d, board).
  - In the overlap mode of GoW2 the texture is the frame. Before WUPD, each pixel write made its line of `gs_texc` invalid.
    The next pixel then needed a fill of 16 words. M10c: 2.06 M fills for 10 frames, overlap primitives 6 % of the pixels
    and 26 % of the clocks.
  - Fix: write update (`gs_texc_store` WUPD). A write into a valid line writes its bytes into the 4 copies. Rule: in the
    snoop clock S1 must not decide a quad with a lane in the line of the write. Else a fill loads a line that is valid
    in another way. Then the cache has 2 ways with the same tag (`gs_texc_tb` found this error with WUPD).

- **K111 TEX_HUM makes GoW2 slower** (2026-11-11, M10b and M10c, board).
  - M10b (TEX_HUM = 1) 197.30 ms, M10c (TEX_HUM = 0) 173.75 ms for each frame. In the overlap mode the queue takes a request
    only if it has no request (`i_issue_safe`). The extra queue stages then add to each texel read.
  - Rule: build the bitstream with `GS_TEX_HUM=0`.

- **K121 A fixed point bilinear filter must round, and 4 fraction bits are not sufficient for GoW2** (2026-11-11, PLAN D17, PLAN_PERFORMANCE, host).
  - Test: `ps2gsreplay gow2.gsd` with `PS2_GS_LIN_FIXED` (fork `b52e77d`), compare the pictures of frames 240, 300 and 320 with the float filter.
  - `PS2_GS_LIN_FIXED=T` (4 fraction bits, each step truncates): maximum difference 25, mean 4.7, the picture is darker.
    The feedback sprites of GoW2 read their own result. Thus the truncation error of each pass adds.
  - Rule: the fixed point filter uses weights of floor(fraction * 256). The horizontal steps are exact. The vertical step rounds.
    The reference is the CPU GS with `PS2_GS_LIN_FIXED=8`. `gs_texlin_q` (generic FIXED) has this arithmetic in 4 clocks.
  - Measure the picture difference on a dump with feedback effects before a class R change. A single frame does not show the sum of the errors.

- **K126 Two texture lanes behind the planes give the TRIANGLE with texture in tiles** (2026-11-11, PLAN_PERFORMANCE, simulation, route, board).
  - `gs_tri_cov` gives a tile of 4 x 2 positions with a mask. `gs_ttile` sends the pixels as pairs. Each pixel of a pair has a `gs_dda_eval` and a `gs_texlane`.
  - `gs_texlane` uses the units of the texel pipeline of the core (`gs_texlin_addr`, `gs_texc`, `gs_texture`). Thus the colours are equal to the pixel path.
  - `gs_tile` gets the tiles as a stream and does all tests with its 8 `gs_pixel` units.
  - The texture units of the lanes get the register writes and the CLUT words of the core in the same clock. The lanes must be empty at a write.
  - A tile write makes its line invalid in each texture cache (snoop port). Each lane cache fills the same line again. The fill rate is the next limit.
  - The run logs of `gs_core_tb` have millions of lines. Many scratch runs in parallel fill the disk. Keep only a summary of each log.

## 12. gs_top and the Linux side

- **K58 gs_regs: registers of the FPGA GS for Linux** (2026-11-08). `gs_regs.vhd` is an AXI4-Lite slave (4 KiB).
  `gs_regs.h` has the same map for C. `gs-regs-check.sh` compares the offsets of the VHDL, of the testbench and of the
  header (38 offsets) and the ID and reset values. The 27 offsets of `gs_top_tb.vhd` must also be in the header.
  - 0x000 ID 0x47530001. 0x010 to 0x024 GIF ring (`gs_gifdma`). 0x030 to 0x03C frame buffer (`gs_fbout`). 0x040 and
    0x044 flush (`gs_memarb`). 0x050 to 0x058 display start, TV, PAL, EXT_VSYNC, vsync count. 0x060 and 0x064 IRQ enable and status.
  - The privileged GS registers are 64-bit pairs. Window 1 is at 0x100 + n x 0x10 (PMODE to BGCOLOR, as 0x1200_0000).
    Window 2 is at 0x200 + m x 0x10 (CSR, IMR, BUSDIR, SIGLBLID, as 0x1200_1000).
  - CSR (bit layout of the fork `gs.cpp`): the events SIGNAL, FINISH, HSINT, VSINT, EDWINT are write-1-to-clear. An
    event in the same clock as the clear wins. CSR bit 9 gives a pulse on `o_gs_reset`. IMR resets to 0x7F00.
  - `o_irq` = (CSR events AND NOT IMR mask) OR (frame done, frame drop, GIF idle with their enable bits).
  - An unmapped address gives OKAY and reads 0. All outputs to the GS units are registers.
  - DISP_CTRL bit 4 EXT_VSYNC (RW, reset 0, port `o_disp_ext_vsync`) selects the vsync source of `gs_vtimer` in
    `gs_top`: 0 the internal timer, 1 the external vsync. A write to DISP_CTRL changes TV, PAL, AUTO and EXT_VSYNC
    together, thus a write without bit 4 gives mode A. `gs_regs.h` has `GS_REGS_DISP_CTRL_EXT_VSYNC`.
    `gs-regs-check.sh` compares the bit defines of the constants `C_BIT_<name>` (K79).
  - First state: 4472 checks PASS, 15 mutations FAIL, Vivado OOC 1159 LUT, 1445 FF, WNS +0.515 at 4.0 ns. Now (2026-11-08):
    5020 checks PASS, 85 mutations FAIL. GIF_CTRL bit 1 UNPACK_RESET and MEM_CTRL bit 1 CLEAR are pulses. MEM_STATUS
    bit 3 is CLEAR_BUSY, bit 4 is CLEAR_DONE (write-1-to-clear) (K79). Then: 5166 checks PASS, 112 mutations KILLED.
  - MEM_STATUS bit 1 ERROR is write-1-to-clear (2026-11-08). A write of 1 gives one clock pulse on `o_mem_err_clr`.
    `gs_top` sends it to `i_err_clr` of `gs_memarb` and `gs_mem`. The units keep the flags, a new error in the clock
    of the pulse stays set. A read after the write response handshake shows the cleared bit.
  - Open: the FINISH delay and the pending count of the fork are not in the block. `gs_core` must drive the event
    inputs and `i_sig_*`.

- **K60 gs_top: the GS units in one top level** (2026-11-08, `gs_top_tb` and `gs_top_core_tb`). `gs_top.vhd` joins `gs_regs`,
  `gs_gifdma`, `gs_memarb`, `gs_mem`, `gs_pcrtc` (`MEM_VAR`) and `gs_fbout`. The generic `CORE_EN` (default false) puts `gs_core`
  and `gs_events` inside. Without `CORE_EN`, ports connect a core outside: the GIF quadwords, the clients 1 and 2 of
  `gs_memarb`, and the events SIGNAL, FINISH and SIGLBLID. With `CORE_EN` = false the unit works as before. The 7 configurations of
  `gs_top_tb` give the same logs and the same end times as with the old files.
  - Three AXI4 master ports without ID: `m_gif_axi_*` (read), `m_mem_axi_*` (read and write), `m_fb_axi_*` (write).
    The block design joins them in an interconnect.
  - `gs_vtimer` is optional (generic `VT_ENABLE`, default false). Without it, the ports `i_vsync`, `i_hsint` and
    `i_field` give the video events. With it, these ports have no function, and `VT_CLK_HZ` gives the clock frequency.
    The register bit EXT_VSYNC (DISP_CTRL bit 4) selects mode A or B, and `i_ext_vsync` is the asynchronous vsync.
  - GIF idle is 1 if `gs_gifdma` is stopped, or if the ring is empty and the idle input is 1 for 4 clocks. With `CORE_EN`,
    the idle input is `o_idle` of `gs_core` and an empty event queue of `gs_events`. The `o_idle` of `gs_gifdma` alone does
    not show an empty ring.
  - Test: an AXI4-Lite driver acts like Linux. Configurations 1 to 4 test frames of the CPU GS (host and direct
    load, START and AUTO) and IRQ with W1C. They also test that an AXI write error gives a dropped frame. Other tests:
    GIF ring with wrap and abort, core ports, flush by register. Configuration 5 has `VT_ENABLE = true` (exact clock of each vsync and hsync in mode A,
    random external vsync in mode B). The checks include an AXI error
    response of `gs_mem`, DISP_STATUS with `gs_fbout` busy, the GIF idle settle time (6 clocks or more) and `i_edwint`.
  - Phase E2 tests both error flags with W1C. The testbench forces `m_rvalid` in `gs_top` for one clock (external
    name, VHDL-2008 force) to test `a_err` of `gs_memarb`. Not testable in `gs_top`: an error in the clock of the
    clear pulse (the unit tests check it). 7 configurations PASS, 38 mutations FAIL (nvc).
  - `gs_fbout` does not go through Vivado 2025.2. `aw_rep` and `w_rep` get the value 2 at V_REP = 1 (range error).
    The 3D array `ring` gives 163840 flip-flops (the 16 GB limit stops the run). A copy with 4 RAM banks and the
    range 0 to 2 passes GHDL.
  - With the burst pipeline of `gs_gifdma` (K54), `gs_top` has 7764 LUT, 4679 FF and 24
    BRAM, WNS +0.047 ns at 4.0 ns. With the third `gs_mem` (K50) WNS is +0.458, the worst path is between
    `gs_pcrtc` and `gs_fbout` (15 levels). With the stall path: 7653 LUT, 4696 FF, 24 BRAM, WNS +0.590 at 4.0 ns. With the
    burst path of `gs_fbout`: 7596 LUT, 4620 FF, WNS +0.436 ns. The worst path is the stall path of `gs_fbout` (16 levels).
  - `gs_fbout` does not compare the row count with `i_height`. A frame with fewer rows gives `o_frame_done`. A short
    row drops the frame. `gs_pcrtc` always sends full frames, thus this is open, not a defect now.
  - `gs_top` connects `o_ready` of `gs_fbout` to `i_ready` of `gs_pcrtc` (generic `STALL_EN`, default true). A 2x2
    repeat passes (configuration 6). Without the stall, frame 197 drops. Configuration 6 has `FB_GAP_PCT` 40 to get stall
    clocks: with a fast slave the burst path gave only 30. Configuration 7 has `STALL_EN` false.
  - Core inside (`CORE_EN` = true, 2026-11-08, `gs_top_core_tb`). The ports of the outside core have no function then.
    - GIF path: `gs_gifdma` gives each quadword to `gs_core` with valid and ready. The path number is 3, because the ring is the
      DMA path. PATH1 and PATH2 are not in `gs_top`. `gs_events` can stop the stream (see below).
    - Memory path: the write port of the core is client 1 of `gs_memarb`. The read port is client 2. `gs_memarb` and `gs_mem`
      already passed `i_nmask`, thus they did not change. The core keeps its write request until the client is ready.
    - The core keeps `o_rd_valid` too, but it can change `o_rd_addr`. Texel reads and pixel reads share the port, and the pixel
      read has priority. This is correct, because the arbiter and the core count a request at the clock edge of valid and ready.
    - A read response comes 4 clocks after the request at the earliest. A miss waits for the DDR. The core accepts any latency.
      The read data of all clients is one vector (`o_rdata`), valid with the response bit of the client.
    - The byte enable of the core is the OR of its nibble bits. `gs_mem` writes a nibble only if both enables are 1. Thus the
      nibble mask has all the information. Only a PSMT4 IMAGE transfer needs it (single nibbles).
    - New register CORE_STATUS (0x070, read only): bits 15 to 0 are the sticky flags of the core, bit 16 is IDLE, bit 31 is
      PRESENT. Without the core it reads 0. `gs_regs.h` and `gs-regs-check.sh` have the offset (38 offsets now).
    - GS reset: CSR bit 9 (pulse `o_gs_reset`) resets `gs_core`, its GIF unpack state and `gs_events`. It clears the flags.
      Before the write, the software stops the ring (GIF_CTRL) and waits for GIF idle. A reset with a primitive in progress, or with
      an open read, gives wrong data.
    - `gs_core` does not handle the registers SIGNAL (0x60), FINISH (0x61) and LABEL (0x62). `gs_events` has its own `gif_unpack`
      that sees the same quadwords. It puts each write into a queue of 8 entries. It gives the event to `gs_regs` when the core is
      idle for 4 clocks. Thus an event comes after the last pixel write of the earlier primitives. If the stream has no gap, it comes
      after the data behind the write too.
    - The queue gives a stop signal at 5 entries, and the stream waits.
    - An output of `gs_core` for the register writes is the better solution. Do it after the work on `gs_core` ends.
    - `gs_regs` does not count a FINISH that comes while CSR.FINISH is set (open, K58).
    - `gs_core` needs a reset of more than 7 clocks in a simulation. A short reset can set flag 10, because the pipeline of
      `gs_pixel` gives undefined values. The testbench uses 20 clocks.

- **K61 gs_vtimer: vsync, hsync and field for gs_top** (2026-11-08, `gs_vtimer_tb`). `gs_vtimer.vhd` makes `o_vsync`,
  `o_hsync` and `o_field` for `i_vsync`, `i_hsint` and `i_field` of `gs_top`.
  - Mode A is an internal timer. A line accumulator (NUM / DEN, no division) gives the exact line rate 15750000 / 1001
    Hz (NTSC) or 15625 Hz (PAL). With interlace a field has 263 and 262 (NTSC) or 313 and 312 (PAL) lines. Thus the
    field rate is 60000 / 1001 Hz or 50 Hz. Without interlace a field has 263 or 313 lines (assumption, not measured).
  - PAL and INT change at the next vsync. FIELD toggles only with INT (assumption).
  - Mode B takes an asynchronous vsync through 2 flip-flops and an edge detector: one pulse for each edge, 2 to 3
    clocks late. Each external vsync starts the line counter again.
  - Base system: the ZCU106 design has no vsync pin. The only frame signal is `frmbuf_rd/interrupt` (pl_clk1, a level
    that the driver must clear). `hdmi_video.tcl` (zybo-z7-20, rk7100) has the pin `vid_vsync` (pix_clk).
  - `gs_top` has the instance (K60). The select is the register bit EXT_VSYNC (K58).
    A reset gives mode A. A change of the bit starts the timer again.
    After a restart in mode B, the first external vsync starts field 1. Field 0 is the wait time.

- **K62 gsfpga: C library for the FPGA GS on Linux** (2026-11-08, host test, no board). `firmware/recomp/tools/gsfpga/`
  has `gsfpga.c`, `gsfpga.h` and `test_gsfpga.c`. The library uses `gs_regs.h` for all offsets and bits and follows the
  register sequences of `gs_top_tb`.
  - Register access goes through a table of functions: UIO (with the interrupt), `/dev/mem` (poll of IRQ_STATUS) or a
    model. The ring writer keeps one quadword free, splits a write at the ring end and uses aligned 64-bit stores.
  - A flush waits for FLUSH_BUSY 0 and clears FLUSH_DONE first. A frame waits for DISP_STATUS BUSY 0 and clears old
    results first. A CSR write with bits outside 0 to 4 has no effect (no GS reset by mistake).
  - Not tested: the UIO interrupt on a real device, `/dev/mem`, the barriers, the cache clean and the hardware.
  - MEM_STATUS ERROR: `gsfpga_mem_error_clear` writes the W1C bit and reads it again (`GSFPGA_E_MEM` if it stays).
    `gsfpga_mem_flush` does not clear the bit, thus no error is lost. `gsfpga_reset` clears it. Host test: 1450 checks.
  - `gsfpga_play` (2026-11-08, host test, no board) sends a GS dump (`docs/gs-dump.md` of the fork) to the FPGA GS. It
    uses only the API of `gsfpga.h`. Files: `gsfpga_play.h`, `gsfpga_play.c`, `gsfpga_play_main.c`, `test_gsfpga_play.c`.
    - GIF records: the quadwords of all paths go into one ring in the order of the file. One tag walker for each path
      counts the packets and finds open packets.
    - RESET kind 0 and 1: the tool waits for GIF idle, then it writes CSR RESET. RESET kind 2 needs no action if no
      packet is open.
    - VSYNC record: the tool waits for the next change of VSYNC_COUNT (`--pace vsync`) or for the frame time (`--pace
      timer`), then for GIF idle. It writes PMODE, SMODE2, DISPFB1, DISPFB2, DISPLAY1, DISPLAY2 and the bits TV and
      PAL of DISP_CTRL, then START (not AUTO). If PMODE EN1 and EN2 are 0, it starts no frame.
    - The FPGA cannot do three events. The first is a READ record (no read path to the host, `gs_core` flag 7). The
      second is a GIF reset with an open packet (no GIF reset register). The third is a GIF record while another path
      has an open packet (no path field in the ring). The tool counts each event and prints a warning. `--strict` stops (exit code 4).
    - `--clear-gs-mem` writes a GIF IMAGE transfer of 4 MiB before RESET kind 0. The FPGA has no register that
      sets the GS memory to zero. Tested only with the model.
    - The 13 dumps of `make homebrew` have no READ record, no interleaved record and no GIF reset with an open packet.
    - Test (`make test` step 7): 2829 checks, 0 errors. A register model checks the ring content bit for bit and the
      pointer protocol. It also checks the order of resets and START against the GIF data, and the display registers
      at each START.
      Agent runs: 93 mutations of the tool fail the test, also PASS with gcc, ASan and UBSan, and qemu-aarch64. 12 real
      dumps replay on the model.
    - Not tested: UIO and `/dev/mem` on the board, the interrupt, `gs_vtimer`, the hardware.
  - `--times` (2026-11-08, host test, no board): the engine measures its parts with CLOCK_MONOTONIC and
    prints them after the statistics (lines `times:`). Parts: setup (with the frame buffer clear), ring
    writes (calls, bytes, MiB/s), GIF idle waits, frames (START to frame done), pace waits, rest. The parts
    do not overlap, thus the rest is the total minus the parts. Also the slowest vsync interval, its index
    and its parts.
    - Before each ring write the engine reads the free space (`gsfpga_gif_free`). A write with enough free
      space cannot wait, thus these writes give the store rate of the A53. The other writes include the
      waits for the GIF reader. The read is outside the measured time (it goes to the rest).
    - Without `--times` the engine reads no clock for this, and the output does not change. The board
      suite parses the same lines with and without the option (dry run of `gs-board-suite.sh`).
    - Test (`make test` step 7): 5153 checks, 0 errors (before: 2829). The model gives fixed delays
      (setup 500 us, core latency 300 us, one frame of 100 ms, the timer). The checks: the sum of the parts
      is not more than the total. Also the counts of the calls and the waits, and the slowest interval at the slow
      frame.
    - The matrix runs again with `--times`. Agent runs: gcc with ASan and UBSan PASS,
      qemu-aarch64 PASS. 15 of 16 mutations of the times code fail the test. The survivor reads the clock
      also without `--times`, which the model cannot see.
    - Not tested: the times on the board.

- **K77 The UIO interrupt line stays off after an earlier process** (2026-11-08 14:20, ZCU106, bitstream 4, PLAN M6e).
  - Symptom: `PS2_GS=fpga` with debug-helloworld took 200 ms for each vsync (30 frames in 5.9 s, user time 0.05 s).
    `PS2_GS_FPGA_VERBOSE=1` shows the time of each vsync step: "frame wait 200.2 ms", the value of `kFrameUs`.
  - Cause: `uio_pdrv_genirq` switches the line off at each interrupt. Only a write of 1 to the UIO device switches it
    on again. A process that stops after a wake and before the rearm leaves the line off. `open_common` of `gsfpga.c`
    set `irq_armed = 1`, thus no wait wrote the rearm. Each `poll()` ran to the timeout, then the status bit was set.
  - Fix in `gsfpga.c`: `open_common` sets `irq_armed = 0`, thus the first wait enables the line. A `poll()` timeout also
    sets `irq_armed = 0`. Result: frame wait 1.5 ms, 600 frames in 1.06 s. `/proc/interrupts` shows the line as `gs`
    (GIC 127, level).
- **K227 The runtime reports the CORE_STATUS flags of `gs_core` at the end of each run** (2026-11-21, fork `d3489ef`, host unit test and board, PLAN O24).
  - The destructor of the FPGA backend reads CORE_STATUS and writes one line to stderr: `[gs-fpga] CORE_STATUS 0x...: flags 0x... (names)`.
  - Flag 7 (TRXDIR 1 or 2) is normal: the CPU GS of the backend does these transfers (D15). Each other flag adds "the picture can differ from the CPU GS".
  - The register model takes the flags from `PS2_GS_FPGA_MODEL_CORE_FLAGS`. `make test` step 9 checks three cases (no flag, flag 7, flags 2 and 10).
  - Board, VU24, fight (`sbp/gamen.sh cs1 vu/ps2run-cs` with the run variables of K217): `CORE_STATUS 0x80010000: flags 0x0000 (none)`. EE cycles 55545375724, frame 39.89 ms. PASS.

## 13. Board runs

- **K67 First hardware test of the FPGA GS** (2026-11-08 12:10 to 12:30, ZCU106, bitstream of 12:07, approval of the user).
  - Boot without a write to the card: board reset, stop of U-Boot, `env import` of `uEnv.txt` (K26). Then `tftpboot` and
    `fpga load` of `zcu106_hdmi_gs.bit.bin`, `Image` and `system-zcu106-hdmi-gs.dtb`, `run recomp_args`, `booti`.
  - FAIL: `VSYNC_COUNT` gives 171 Hz in place of 59.94 Hz. Cause: `VT_CLK_HZ` was 199980010 (the estimate of Vivado
    for `pl_clk0`, times 2). Then the ratio of `gs_vtimer` has Q = 19998001, and `f_min(Q, 7_000_000)` cuts it without
    a message. The line rate is 44950 Hz. With exactly 200000000, Q is 800.
  - `devmem2 ADDR w` reads 64 bits on aarch64 (`unsigned long`). An address 4 modulo 8 gives "Bus error" (alignment
    fault on device memory). Use 32-bit reads (`/var/tmp/hb/gs/rd32.py` on the board).
  - `/dev/fb0` (`xlnxdrmfb`) accepts no `write` (EINVAL) and no `mmap` (ENODEV). Thus `gs_fbshow.py` cannot copy to the
    HDMI console. A picture on HDMI needs a DRM client (dumb buffer and modeset).
  - DRM client `gs_drmshow` (`firmware/recomp/tools/gsfpga/gs_drmshow.c`, raw ioctls, no libdrm): it finds the
    connected connector (`/dev/dri/card2`, connector 39, CRTC 35). It makes a dumb buffer, sets the mode and copies the
    GS front buffer 5 times in each second. `--bars` shows color bars, `--mode WxH` selects the display mode.
  - FAIL: no picture at 1280 x 720 (30 Hz and 60 Hz), also with color bars. The capture shows black. The TX log gives
    "VID Bridge Unlocked" after the first stream and "Unsupported Video by VTC" for each 720p mode. Cause: the HDMI
    design of the base system has 4 pixels per clock. The horizontal front porch of 720p (110) is not a multiple of 4.
  - A modeset at 720p also gave "[CRTC:35:crtc-0] vblank wait timed out". Thus the console of entry 8 (D7,
    `video=HDMI-A-1:1280x720@30`) is black on this design.
  - PS2 modes (12:30): 720x576@50 and 640x480@60 PASS (color bars and the GS picture in the capture). 720x480@60 FAIL
    ("Unsupported Video by VTC": the horizontal sync and back porch, 62 and 60, are not multiples of 4). In 720x576 and
    640x480 all horizontal values are multiples of 4. `gs_drmshow` puts the center of the 1280 x 720 GS buffer at the
    center of the mode. In 720x576 the 640 x 512 PAL picture is complete. D7 is now PAL 720x576@50 (user, 2026-11-08).
  - Interlace: no deinterlacer is necessary for this path. `gs_pcrtc` reads the whole frame for FFMD = 0 and doubles
    each line for FFMD = 1 (header of `gs_pcrtc.vhd`). This is the same picture as the CPU GS (pixel compare above).
  - Scaler for larger modes: `ascal.vhd` of MiSTer (TEMLIB, VHDL, "freely distributed and used for any purpose",
    in `Template_MiSTer/sys/`). It is a stream scaler with an Avalon memory port. It needs
    `avl_axi_bridge.vhd` of [fpga-mister](https://github.com/ohrz/fpga-mister) (GPL-2.0 repository, PLAN D11 applies). Its output must feed the HDMI TX
    with 4 pixels per clock in place of `v_frmbuf_rd` (a change of the base design). Not necessary for D7.

- **K68 Board suite of the FPGA GS** (2026-11-08, PLAN M5ak).
  - `firmware/recomp/tools/gsfpga/gs_fbcmp.py` compares a front buffer PPM (`gs_fbshow.py --ppm`) with a CPU GS
    picture. The placement is the rule of `gs_fbout`: x0 = ((FB_W - W * H_REP) / 2 / 4) * 4, y0 = (FB_H - H * V_REP) / 2.
    A picture that is larger than the buffer starts at 0 and is cut. `gs_top_axi` has H_REP = V_REP = 1.
  - The placements of the 13 dumps (frame 15): 640 x 512 at x 320 y 104, 640 x 511 at x 320 y 104. Also
    512 x 511 (graph) at x 384 y 104 and 640 x 448 (libgs) at x 320 y 136. Also 640 x 224 (debug-helloworld) at x 320 y 248.
  - After a difference the script searches the offset with the fewest differences. It uses an exact row search with
    `bytes.find`, then a sampled search of all offsets with x a multiple of 4. The search is a note. The verdict
    uses the placement of `gs_fbout`. The border outside the picture must be black (`gsfpga_play` clears the
    buffers). A border pixel that is not black is a note (a difference with `--border`).
  - `gs-board-suite.sh` (board, root) replays each dump with `gsfpga_play --strict --verbose --clear-gs-mem
    --frames N`, reads `FB_STATUS`, `FB_COUNT`, `MEM_STATUS` and `CORE_STATUS` with `rd32.py` before and after,
    writes the front buffer and compares it. PASS needs exit 0, the last VSYNC record = N, MEM_STATUS ERROR 0,
    CORE_STATUS bits 15..0 = 0 and an identical picture. `timeout` stops a replay after its limit (SIGTERM,
    then SIGKILL after 10 s). `gs-board-stage.sh` (PC) copies the suite into `/var/tmp/hb/gs/suite` of the NFS root.
  - `gsfpga.c` clears MEM_STATUS ERROR at the start (`gsfpga_reset`), and the CSR RESET of the dump resets
    `gs_core` (`core_rst`). Thus MEM_STATUS and CORE_STATUS after a run belong to this run. `FB_COUNT` is not
    reset: the suite reports the change of the frames and the drops.
  - All 13 dumps have 600 VSYNC records (`gsfpga_play --dry-run` with qemu-aarch64). The CPU GS frames are 15, 60,
    120, ..., 600. graph has only frame 15, because 579 of its VSYNC records have no circuit (PMODE EN1 = EN2 = 0).

- **K75 Bitstream 4 with K48c (O7) on the board** (2026-11-08, approval of the user).
  - Boot 13:52 through the variables of entry 8 (`recomp_load`, `recomp_args`, `linux_boot_cmd` after `env import` of
    the card, without `run remember`). U-Boot loaded `zcu106_hdmi_gs.bit.bin`, `Image` and `system-zcu106-hdmi-gs.dtb`
    from TFTP. The kernel has `video=HDMI-A-1:720x576@50`. PASS. Note: the autoboot before selected a different entry
    (the last menu choice). Next time select the entry in the menu, then the card remembers it.
  - `gs-board-stage.sh` stopped at `chmod -R` on the result files of the board (owner root). Now it changes only the
    files of the user and skips `results/`.

- **K86 GoW2 in the game with the FPGA GS: frames equal to the CPU GS** (2026-11-08 16:22 to 16:53, bitstream 5).
  - The x86-64 run without `PS2_GS` (default mode `gpu`) is not a reference. Its frames 600 and 1200 differ from
    the CPU GS (79 % of the pixels, at most 11 levels). Use `PS2_GS=cpu` for each reference picture.

- **K119 The slow thread mode (C1) was an old board program with a picture read-back** (2026-11-11, PLAN O21, board).
  - Rule: build the board program from the pinned fork commit before a measurement. Put the commit into the name of the program (`vu/ps2run-fpga-c437384`).
  - Build: `RECOMP_SYSROOT=firmware/build/zcu106/recomp/sysroot RECOMP_LD=<Vitis>/gnu/aarch64/lin/aarch64-linux/bin/aarch64-linux-gnu-ld RECOMP_CPU=cortex-a53 ninja -C _Checkouts/ps2-native-recomp/build/a64-lead ps2run`.

- **K131 A pad script and a saved state bring a test into the game** (2026-11-12, fork, board and host).
  - `ps2run --press frame:button[+button][:frames]` gives the input by frame number. The EE cycles are equal on the PC and on the board,
    thus the same script gives the same game on the two machines.
  - GoW2: cross at frame 400 (new game) and at frame 500 (difficulty). The intro video ends near frame 9300. The first fight starts near frame 9400.
  - `--save-state frame:file` on the PC, `--load-state file` on the board: a state of the PC (x86-64) loads on the board (aarch64).
    The pictures of the frames 9300 and 9600 are equal. The board run starts at frame 8900 and needs no video.
  - Board scripts: `sbp/gamel.sh` (fight from the state, frame time, pictures each 300 frames, GS counters each 5 seconds), `sbp/presses.txt` (pad script).
  - The GS counters have 32 bits and wrap after 21 seconds at 200 MHz. Use the difference of two samples that are 5 seconds apart.
  - The state file and the pictures are game data: do not put them into a repository.

- **K134 A line with different Z values at its vertices needs a Z for each pixel** (2026-11-12, bitstreams S8b and S8c, board, host, sim).
  - Fault: 2 of 8 pictures of the fight of GoW2 differed from the CPU GS (frame 10500 in 319 pixels, frame 11100 in 942 pixels).
    The result was the same with VU1 on the CPU and in the FPGA.
  - Cause: the game draws lines (sparks) with different Z values and a Z test. `gs_core` gave the Z of vertex 0 to all pixels and set flag 3
    of CORE_STATUS (feature not supported). Proof: the CPU GS with a flat line Z gives the picture of the board bit for bit.
  - Fix: `gs_line` gives a Z for each pixel: z0 + sign * floor(|z1 - z0| * i / steps). One divide for each line, then an add for each pixel.
    The CPU GS has the same rule with `PS2_GS_TRI_FIXED` (fork `91e89fb`). The 8 host pictures are equal with the float rule and the integer rule.
  - Sim: `core_random` makes lines with different Z values if `PS2_GS_TRI_FIXED` is set. 6 random cases PASS, the old unit FAILS one of them.
  - Board, S8c: the 8 pictures of the fight (frames 9000 to 11100) are equal to the CPU GS. Fight 91.23 ms, title menu 42.56 ms for each frame.
    Route: 177920 LUTs (77.22 %), WNS −0.648 ns at 200 MHz (6328 endpoints). The worst paths are not in `gs_line`.
  - Method: a frame simulation of `gs_core_tb` shows the sticky flags of the core. The runtime must report the CORE_STATUS flags of a board run.
  - Tests that did not find the cause: 3000 triangles of less than one pixel are equal to the CPU GS. 3000 fan triangles (Gouraud, blend, Z test) are also equal to the CPU GS.
  - A GS dump of a run with `--load-state` has the loaded state (fork `569c7b6`). Thus one frame of the game runs in the simulation.

## 14. Sound and input devices

- **K82 HDMI audio: [fpga-mister](https://github.com/ohrz/fpga-mister), `zcu106_hdmi_gs` and the runtime** (2026-11-08, study of the audio agent, PLAN O13).
  - `xilinx-hdmi-tx.ko` contains the audio part (codec DAI, ACR N value, audio InfoFrame). The device tree properties
    `xlnx,audio-enabled` and `xlnx,xlnx-hdmi-acr-ctrl` switch it on. The kernel has
    `CONFIG_SND_SOC_XILINX_AUDIO_FORMATTER=y` and `CONFIG_SND_SOC_XILINX_PL_SND_CARD=y`. A new kernel is not necessary.
  - `hdmi_acr_ctrl` 1.0 is hidden in the IP catalog, but `create_bd_cell` works (`C_EXDES_TOPOLOGY 1`, Tx only).
  - The runtime gives 48000 Hz, 16 bit stereo to `ps2::set_audio_sink`. Only the window run and the web run set a sink.
    The root file system has `libasound.so.2`, but no ALSA headers and no alsa-utils.

- **K83 Prototype of the AMD audio path** (2026-11-08, scratch `audio/` of the audio agent, no repository change).
  - `zcu106_hdmi_gs_audio.tcl` after `zcu106_hdmi_gs.tcl`: `validate_bd_design` PASS.
  - Implementation without a clock constraint: WNS -2.936 ns on 93 reset paths from `rst100` into `aud_fmt`, because
    the MMCM makes `aud_clk` from `pl_clk0`. With `set_clock_groups -asynchronous` for `aud_clk`: WNS +0.126 ns,
    WHS +0.010 ns, GS clock +0.270 ns, 101785 LUT, 49.5 BRAM. No bitstream written.
  - Device tree overlay: dtc and fdtoverlay PASS. ALSA output through `dlopen` of `libasound.so.2`: x86-64 PASS,
    aarch64 with qemu PASS (plugins `null` and `file`). Board: NOT RUN.

- **K85 HDMI audio in `zcu106_hdmi_gs`: integration of option A** (2026-11-08, audio2 agent, scratch `audio2/`, PLAN M7).
  - `zcu106_hdmi_gs.tcl` section 5 adds the audio path when `AUDIO_EN` is 1 (default). `build-gs-dtb.sh` applies
    `zcu106-hdmi-gs-audio.dtso` with the same value. The DTB must agree with the bitstream: a node of a missing AXI
    slave gives an external abort at the probe of the driver. `AUDIO_EN=0` gives the DTB of before (dts diff empty).
  - `clk_wiz` calculates the MMCM values again when the validation propagates the input frequency (99.990005 MHz).
    Values set before the propagation are lost. Fix: one `validate_bd_design`, then `OVERRIDE_MMCM` with M 88.75,
    D 9, O 40.125. With pl_clk0 at 99999999 Hz this gives 24.575975 MHz (-1.0 ppm). The default values give +140 ppm.
  - Implementation with the constraint `zcu106_hdmi_gs_audio.xdc` (asynchronous clock group of `aud_clk`):
    `make build` PASS, timing met. WNS +0.126 ns (`clk_pl_1`), WHS +0.010 ns, GS clock +0.270 ns, `aud_clk` +37.095 ns.
    Resources: 101785 LUT (44.2 %), 49.5 BRAM, 78 DSP. The routed MMCM has M 88.75, D 9, O 40.125.
  - Runtime (fork `host/alsa_out.cpp`): without `PS2_AUDIO_ALSA` the run without a window uses the HDMI card if
    `/proc/asound/cards` has the ID `xlnxhdmisndcard`. `PS2_AUDIO_ALSA=0` switches the sound off. The sound does not
    set the pace. `push()` never waits, the sound above 500 ms is dropped. The device thread uses the non-blocking mode
    with waits of max. 100 ms.
  - The SPU2 runs only after a program writes an SPU2 register. The gsKit samples give 0 s of sound.
  - The ALSA plugins `null` and `file` have no clock. The device thread then uses one CPU core. Use them only in tests.
  - At 0.8 s for each frame the SPU2 makes 20 ms of sound for each frame. A gap of more than 0.25 s is a "held" game
    for `SoundPipe` (`kStall`), thus no stretch. The HDMI output has short sound pieces with silence between them.

- **K91 HDMI audio on the board: bitstream of K85** (2026-11-08 17:40 to 17:58, scratch `audio2/out`, PLAN M7e).
  - Boot entry 8 with `zcu106_hdmi_gs.bit.bin` and `system-zcu106-hdmi-gs.dtb` of K85: PASS. `xlnx_snd_card` gives
    "registration failed" until `xilinx_hdmi_tx` is loaded (15.8 s), then the card `xlnxhdmisndcard` is registered.
  - The first tones after the boot had gaps of 230 to 240 ms (capture and user). After a new mode set of 720x576@50
    with `modetest -M xlnx -s 39@35:720x576-50`, the user heard the tone without gaps. Possible cause: the boot sets
    the mode before the sound card exists. The runtime sets the mode itself (`PS2_GS_FPGA_MODE`).
  - `modetest` with 1280x720@60 gave "vblank wait timed out", then the tone stopped. A mode set of 720x576@50
    repaired the output. Do not change the mode of `zcu106_hdmi_gs` to 720p.
  - The HDMI capture device is not a good instrument. A clip gave 1.3 s of audio in 10 s without sound. Once it gave silence
    while the user heard the tone. Use the ear of the user as the reference.
  - `/dev/uinput` was a static node of root with mode 0600 after the reboot, because the module was not loaded. Then
    the remote keyboard cannot make its device. `modprobe uinput` applies the rule of K81. `make install` now writes
    `/etc/modules-load.d/uinput.conf`.

## 15. GS performance

- **K88 Fill rate of `gs_core` in the GoW2 title menu** (2026-11-08, fill agent, simulation with nvc, scratch `fill/`).
  - Frame 238 has 8.29 M pixels and 6976 primitives. The board needs 157.6 M clocks (788 ms), about 19 clocks for each
    pixel. The mean of 2.7 M pixels for each frame includes the load screens.
  - Method: `gs_top_core_tb` with counters for each clock class and windows of the GoW2 GS stream. The DDR model has 40 to
    48 clocks of latency (an assumption). Frame estimate from the windows: 150.0 M clocks (board 157.6 M).
  - Textured, bilinear, Gouraud triangles: 9.7 to 11.0 clocks for each pixel (mean 10.16). The one 32-bit word port of
    `gs_mem` is the limit: 7.0 to 7.4 port slots for each pixel. The port is busy in 89 % to 97 % of the clocks, and a
    blocking miss costs about 66 clocks. A cache of 256 KiB in place of 64 KiB gives only 3 %. With 100 to 116 clocks of DDR latency
    the triangles need 23 % more clocks.
  - The overlap rule of `gs_core` (texture range against the frame or Z range: one pixel at a time) fires for 235 of
    269 textured sprites. These sprites belong to post-processing passes. They have 13 % of the pixels and about 55 % of the frame
    time. They need 115 clocks for each bilinear pixel and 30 for each point pixel. The rule is too wide: it counts the Z range also without a Z write
    (ZMSK 1) and the full TH rows of the texture.
  - Prototype P1 (the Z range counts only for a Z write): window w5 -33.5 %, w7 -13.8 %. The memory images are
    byte-identical, and 32 of 32 random runs PASS. No random run puts a texture into the Z range (K36), thus P1 needs targeted tests.
  - Next limits after the rule: the bilinear filter (4 clocks for each sample) and the box scan of `gs_tri_iip`. In the
    box scan, 24 % to 38 % of the positions are inside the triangle. Setup and drain cost about 300 clocks for each textured primitive.

- **K108 GoW2: bilinear triangles have 64 % of the pixels** (2026-11-11, CPU GS replay of `gow2.gsd`, 330 vsyncs).
  - Fork `1510c53`: `PS2_GS_PIXSTAT=1 ps2gsreplay gow2.gsd --stats`. The count is the pixels inside the scissor, before the tests.

    | Class | Primitives | Pixels |
    |---|---:|---:|
    | Triangle, bilinear texture, blend | 699216 | 581185760 |
    | Sprite, no texture, blend | 15040 | 183042048 |
    | Sprite, bilinear texture, blend | 12209 | 67977216 |
    | Triangle, no texture, blend | 3880 | 22954068 |
    | Triangle, nearest texture, blend | 3232 | 22937600 |
    | Sprite, nearest texture, no blend | 3200 | 22937600 |
    | Sprite, no texture, no blend | 1 | 229376 |

  - Total 901.3 M pixels, about 2.73 M for each vsync of the dump. The title menu has more: frames 231 to 240 have 7.84 M pixels
    for each frame (K92). At 50 frames each second and 200 MHz that is about 2 pixels in each clock. One pixel path gives at most 1.
  - The quad path without `gs_tri_qtex` (`GS_QTEX=0`, K105) draws only the triangles without texture: 2.5 % of the pixels.
  - Rule: a 4-lane path helps GoW2 only with bilinear triangles. Sprites without texture are the second class (20 %).

- **K122 The texel loop of the overlap rule: count the clocks of the loop** (2026-11-11, PLAN_PERFORMANCE, simulation, board). Only the stages in the loop count.
  - `gs_texture` had its own address unit of 16 clocks behind the address unit of the core. The core now gives the fractions (`GS_LIN_DIRECT=1`).
    Look for such copies of a unit in a serial path before other work.
  - The integer path of `gs_texlin_addr` (FASTSUB) gave no gain in the loop: the address does not depend on the write of the pixel before.
    A unit in front of the loop only sets the start time of a primitive. Check the dependency before the work.
  - `gs_texfn` was used two times with 4 clocks, but the second use needs only the TFX stage (FN_ONLY, 1 clock).
  - The picture check for class R: run the CPU GS on the board with `PS2_GS_LIN_FIXED=8` (`sb3/ref.sh`) and compare frame 400 with `cmp`.

- **K127 A diagonal scan order removes the texel loop of a sprite that copies the frame on itself** (2026-11-12, PLAN_PERFORMANCE, simulation, route, board).
  - Find the groups of a counter class on the host first (`PS2_GS_OVLSTAT=1`), then simulate each group (`core_random` FEATURES 32768). One group of 80 sprites had 23.1 clocks for each pixel.
  - A bilinear sprite with scale 1 on its own frame reads 4 pixels. These are (x − 1, y − 1), (x, y − 1), (x − 1, y) and (x, y). All are on diagonals before the pixel.
    `gs_tri_cov` gives the positions in the order of x + y (`i_diag`). Then no pixel waits for the pixel before it: 2.87 clocks for each pixel.
  - The CPU GS model comes first (`PS2_GS_SPR_FIXED=1`): a SPRITE with texture uses the integer planes of a triangle with 3 vertices of the box (K125).
    The plane values are exact for scale 1. Thus frame 240 does not change. Frame 400 has a new reference (md5 `b1c20debf10bae975cce4f38ac70fea3`).
  - Own word rule: a TRIANGLE with FST and the nearest filter that reads the frame word of its own pixel has no overlap. The condition is U − X and V − Y equal at the 3 vertices and in 0 to 15.
  - `GS_SPR_FIXED=1` enables the sprite path, the diagonal order and the own word rule. `core_random` has the own word rule in its model if `PS2_GS_SPR_FIXED` is set.
  - The frame and the Z buffer can have the same base, if the pass does not use Z. `gs_tile` rejects touching page ranges only for a primitive that reads or writes Z.
  - Split a fork patch in two commits without the interactive mode: write the hunks of one commit to a file and use `git apply --cached`.

- **K130 4 texture lanes need a register stage for the lane requests and 4 block RAMs for each data copy** (2026-11-12, bitstream S8b, route, board).
  - S8b: 4 texture lanes in `gs_ttile`. Title menu 42.06 ms for each frame (S7a 45.15 ms). 65.64 M busy clocks in the 10 heavy frames (S7a 73.80 M).
  - Route: 176952 LUTs (76.80 %), 235 block RAM tiles, WNS −0.448 ns at 200 MHz (2257 endpoints). S8b is a measurement bitstream.
  - The cache of a lane takes a line in 4 steps of 4 words. Then each data copy needs 4 block RAMs, not 16.
  - The texture units of the lanes get the register writes of the core one clock after the core. The test loop runs each case with 1, 2 and 4 lanes.

- **K136 The title menu is not the workload of the game** (2026-11-12, bitstream S8b, board and host).
  - Fight of GoW2 (frames 9500 to 11200): 14.9 M GS busy clocks for each frame (81.6 % of the clocks). The heavy frames of the title menu need 6.56 M.
  - Host count (`PS2_GS_PIXSTAT=1` in `ps2run`): about 60654 triangles with bilinear texture for each frame (2.51 M pixels, 6.64 M box pixels).
    Also 8827 triangles without texture and about 535 sprites with 4.33 M pixels.
  - The mean triangle has 46 pixels. The GS needs about one clock for each box pixel. Thus the triangle rate is the limit, not the filter.
  - Rule: select the GS steps with the counters of a fight run (`sbp/gamel.sh`), not with the title menu.

- **K138 `gs_core` draws one primitive at a time, and small triangles pay the serial cost** (2026-11-12, bitstream S8c, sim and code, estimate).
  - Rule 7 of `gs_core`: the front end takes the next FIFO entry only after the last write of the primitive before.
    The setup of `gs_tri_dda` (about 40 clocks) does not run while the primitive before is in the tile stages.
  - Fight frame 10500: about 69900 tile primitives are in progress for 10.24 M clocks. About 6.3 M are decision, setup and drain. Only 1.8 M issue pixels (Estimate).
  - The PSX GPU of `fpga-mister` is serial too. It is fast enough because a PS1 frame has some thousand polygons.
  - Rule: for a workload of small primitives, count the clocks for each primitive, not only the clocks for each pixel.
    The fix is a pipeline of primitives with a FIFO after each stage (`PLAN_PERFORMANCE.md` section 7.4, PLAN O26).
  - Area of S8c: `gs_ttile` 54759 LUTs, `gs_tri_dda` 20656, `gs_pcache` 17681. WNS −0.648 ns. The worst paths are in the IMAGE transfer FIFO and in `gs_texc`.

- **K145 The drain of the lanes is the largest serial cost of a small triangle** (2026-11-12, bitstream S8c HDL, sim of fight frame 10500). The setup is not the largest cost.
  - Probe A (`firmware/recomp/hdl/gs/syn/probe/`): exclusive phases of each primitive in `gs_core_tb`. The frame and the class counters are equal to section 3.5 of `PLAN_PERFORMANCE.md` to the clock.
  - Tile path: 8.727 M clocks. Drain 4.01 M (latency of the lanes 2.08 M, `gs_tile` 1.10 M, texture fill 0.83 M). Setup 2.03 M, raster 1.55 M, decision and check 0.69 M, credit buffer 0.45 M.
  - 39 % of the textured triangles have no tile and cost 27 clocks each. The gap between two primitives is 4 clocks: the command FIFO is not empty.
  - Rule: a primitive pipeline (S9) must let the tiles of the next primitive into the lanes while the primitive before drains. A parallel setup alone removes at most 2 M.
  - The dump of a fight frame: a host run to a state of frame 10499, a second run from that state with `PS2_GS_DUMP`, then `gsdcut.py <dump> <out> 0 1`. The full frame simulation takes about 67 minutes.

- **K146 A tile TRIANGLE with an empty box does not start the check, the setup and the drain** (2026-11-12, bitstream S8d, board).
  - Host statistic of the fight (frames 8900 to 10506): 30.0 % of the textured triangles have an empty box after ceil and SCISSOR. 8.8 % have a box without a pixel.
  - `gs_core` process `p_tte`: 4 register stages compute the box of the record with the rule of `gs_tri_cov` (C_P1 to C_P5). At `tt_dec` an empty box stops `tt_tstart` and `tt_fire_p`.
  - The decision window (`tt_cnt`, 7 clocks) stays. The test is not in `skip`, because a combinational box test at `v_valid` is a long path (WNS of S8c −0.648 ns).
  - Board, fight, all 2400 frames: GS busy 14.864 M to 14.596 M clocks for each frame (−1.8 %). Tile path counter −3.5 %. 8 of 8 pictures equal. WNS −0.267 ns, 178786 LUTs (placed).
  - The frame time does not follow (86.35 ms to 85.80 ms): the vector-unit thread (84.84 ms) sets it.
  - Sim: `core_random` feature 4096 now ends with 24 triangles with an empty box (outside of a small SCISSOR, or between two pixel centres). In 3 runs `gs_core` dropped 13 to 50 triangles. Picture and memory are equal to the CPU GS.

- **K321 Class counters need different checks in `gs_core_tb`** (2026-12-12, M14-T0, nvc).
  - With `PERF_CLASS`, counter 11 counts busy clocks without an active source. It does not count texels.
  - With `DUAL_WR` in class mode, counters 8 and 9 count issue events. They do not count memory transfers.
  - Use the counter map in `gs_core.vhd`. The sum of classes 4, 5, 10 and 11 cannot exceed the busy clocks.
  - All four initial board configuration tests failed the old texel check.
  - Repeat with the corrected testbench (nvc): PASS in all four cases. 559625 clocks for PSM 00 and 01, 884585 for 02 and 0A. Memory and pictures are equal to the CPU reference.
- **K322 The worst path of VU45 is not the largest timing problem** (2026-12-12, M14-T1, report of the routed checkpoint).
  - Method: `get_timing_paths` with one path for each endpoint, grouped by the names of the start and the end registers.
  - GS clock: 10187 endpoints fail. The tile and result FIFOs of `gs_tile` start 785 of them, also the worst one (−1.037 ns).
  - Estimate on the same placement without these start points: 10038 endpoints, WNS −0.974 ns, TNS −2449 ns. Most endpoints also fail from a different start point.
  - About 2800 GS endpoints are in the PATH1 buffer `sb` of `vu_p1ddr`. They start at the block RAMs of the PATH1 FIFO. Eight block RAMs are a chain without an output register.
  - VU1 clock: 3937 endpoints fail. 3415 of them are paths from `tl` (stages of `vu_upper`) to the VF registers, through the hazard check of the lower word.
  - Estimate without the start points `tl`: 2590 endpoints, WNS −0.590 ns. The path inside `vu_fmac` is then the worst.
  - Rule: count the endpoints of each path family before a timing change. Two routes with almost the same sources differ by 1650 ns in the GS TNS (VU44 and VU45).
- **K323 Three timing options are correct on the board, but the route VU46 has more failing paths** (2026-12-12, M14-T1 and M14-T2a).
  - `TILE_RQ=2` (`gs_tile`): the address stage writes the address compare into a table. `TILE_RQ=1` only removes the address check from `direct`. The decisions are equal to the old form in each clock (nvc).
  - `VU_PF_REG` (`vu_xfifo`): output register of the PATH1 FIFO. It costs one clock of latency and keeps the full rate.
  - `VU_FAST` bit 128 (`HZLOC`, `vu_lower`): the hazard of a lower word compares the stages of `vu_upper` directly. It needs the bits 1 and 32. 699 VU1 programs of the fight gave equal issue traces.
  - Out of context: `gs_tile` at 5 ns improves from WNS 0.325 ns to 1.272 ns and loses about 1400 LUTs. `vu1_core` at 6.25 ns shows no gain (+0.027 ns to −0.162 ns).
  - Route VU46 (the three options on VU44): WNS −0.954 ns, but TNS −7672 ns and 22149 failing endpoints. The route needed 49 minutes, VU45 needed 15 minutes. The cause is not known.
  - Board: the pictures are equal to the reference (8 of the fight, 55 of the video). The frame times do not change (`PLAN_PERFORMANCE.md` section 22.12a).
  - Rule: an out of context gain does not predict the result of the full route.

## 16. CPU performance

- **K27 Board run** (2026-11-07, entry 8, Ubuntu 24.04 over NFS, the aarch64 builds of M3, CPU GS, `--frames-dir`).
  7 programs ran on the ZCU106 with an earlier script (same options as `homebrew-board-run.sh`).
  The 74 hashes of the board are the same as the hashes of x86-64 and of qemu.
  `homebrew-board-run.sh` and `make board-collect` did not run on the board (NOT RUN).
  With `--frames-dir`, the runtime uses one thread. Times for 600 frames:

  | Program | ZCU106 (A53, 1 thread) |
  |---|---|
  | `debug-helloworld` | 0.6 s |
  | `graph` | 2.8 s |
  | `draw-cube` | 132.1 s |
  | `draw-texture` | 136.3 s |
  | `gskit-alpha` | 160.3 s |
  | `draw-teapot` | 165.9 s |
  | `draw-vu1` | 200.3 s |

  `draw-cube` on other systems: x86-64 6.9 s, qemu-aarch64 on the PC 83.9 s. The A53 is slower than qemu on the PC,
  thus the homebrew loop stays on the PC (PLAN O5). The speed of a normal run with threads is not known.

- **K87 CPU time of GoW2: code of the VU macros and the IOP copies** (2026-11-08, cpu-gen agent, board 17:10).
  - Fork patch: the VU0 macro instructions with 4 lanes and without branches (AVX2 or NEON), bit-equal to the scalar
    float with truncation. The MAC and status flags of the VU1 programs with NEON (aarch64 only). `iop::write_bytes`
    with `memcpy` in place of `write8` for each byte (CDVD and file paths). New test `tests/vu_macro_simd.cpp`.
  - LTO is BLOCKED: the `ld` of Vivado does not load `LLVMgold.so`, and there is no `ld.lld`.

- **K93 GoW2 vector-unit thread: patches of the cpu-vu agent** (2026-11-08, scratch `cpu-vu/`, board 18:08 to 18:14).
  - Five patches against fork b1bc61d: lazy wake of the render thread (`PS2_LAZY_WAKE_KB`, default 128 KiB), shorter
    `vfix` and `vftoi` (NEON and SSE4.1), `flags_n`. The other patches: VU1 programs keep the vector registers in local variables
    (vurecomp generator version 6, `-fno-unroll-loops`), vector UNPACK on AArch64, `PS2_VU_TIME` report fix.

- **K128 A sampler with one signal for each thread shows who waits for whom** (2026-11-12, PLAN_PERFORMANCE, board).
  - `ITIMER_PROF` gives one sample in 10 ms on the board kernel, and only for the thread that runs. A run of 14 s gave 3076 samples.
  - `firmware/recomp/tools/pcsamp`: a thread of a preload library sends SIGPROF with `tgkill` in each ms to each thread. A thread that waits gives a PC in libc, and the link register gives the caller.
  - Each handler writes its line with `write`. The program can end with `_Exit`, and no sample is lost. The cost is not measurable (45.34 ms against 45.33 ms for each frame).
  - `PS2_VU_TIME` gives the time of an entry program with the programs that it jumps to. The samples give the time of each program itself. The two lists are different.
  - Cross build of a small C file for the board: clang with `--target=aarch64-linux-gnu`, `--sysroot`, `--ld-path` of the Xilinx linker and `-L<sysroot>/ldscripts` (as `cxx-aarch64.sh`).

- **K132 The runtime compiles only the VU programs of a record run** (2026-11-12, fork `b95ebcd`, board and host).
  - The build of GoW2 had the 114 VU1 programs of the title menu. The fight uses other programs. The board has no compiler, thus the interpreter ran them:
    about 1100 ms for each frame, 1042.41 ms in the vector-unit thread.
  - Fix: a record run on the PC through the part of the game (`PS2_VU_RECORD=games/gow2/vu1 PS2_VU0_RECORD=games/gow2/vu0`), then
    `build/tools/vurecomp games/gow2/vu1 generated/gow2 --vu0-dir games/gow2/vu0` and a new build. Result: 609 programs.
  - Board, fight, S8b: 91.33 ms for each frame (emulation 55.30 ms, vector units 90.63 ms, render 38.00 ms). Host: vector units 7.25 ms.
  - The line `[vu1] Statically registered N compiled vector programs` of the log gives the count. The record files are game data: do not put them into a repository.

- **K135 The emulation thread is the limit of the intro video** (2026-11-12, bitstream S8b, board).
  - Frames 1500 to 3300 of GoW2 (MPEG video through the IPU): 64.00 ms for each frame. Emulation 63.82 ms, vector units 0.46 ms, render 1.74 ms.
  - The GS is busy in 4.6 % of the clocks. 20 pictures (frames 450 to 3300) are equal to the CPU GS of the host.
  - Thus a faster GS does not change the video. The MPEG decode needs its own thread or faster code.

- **K139 The vector-unit thread sets the frame time of the fight** (2026-11-12, bitstream S8c, board).
  - Frame 91.23 ms, GS busy 74.6 ms, vector-unit thread 90.55 ms of CPU time. Thus a faster GS alone does not change the frame time.
  - `PS2_VU_TIME=40`: 92664049 calls of 542 compiled programs in 2400 frames (38610 for each frame), 74.0 ms for each frame with the timer.
    Without the timer about 65 ms are programs and about 25 ms are VIF1 and transport. The time is work, not a wait.
  - No single hot program: the two largest have 27 % of the program time. A gain must come from the code of all programs or from VU1 in the FPGA.
  - Replaced by K162 and K165: with VU1 in the FPGA, the vector-unit thread does not set the frame time.
  - The runner ends with `std::_Exit`, which runs no `atexit` function. The report of `PS2_VU_TIME` needs the call `ps2::vu::exit_reports` (fork `cc6eb6b`).

- **K140 The vurecomp tool of the PC was older than its source** (2026-11-12, fork `cc6eb6b`, board).
  - `build/tools/vurecomp` was from 2026-11-07 (generator "vurecomp 5"). The source had "vurecomp 6" since 2026-11-08 (local copies of the vector registers, K93).
    Thus all 609 compiled VU programs of GoW2 had the old code, and each register write went to memory.
  - A new tool (`ninja -C build/tools vurecomp`) and new programs: fight 91.23 ms to 88.30 ms for each frame. Vector units 90.57 ms to 87.34 ms (8 of 8 pictures equal).
  - Rule: after a change in `recomp/`, build the tools again. Check: `strings build/tools/vurecomp | grep 'vurecomp [0-9]'` must give `kGeneratorVersion` of `vurecomp_gen.cpp`.

- **K141 A PMU sampler gives the profile of the fight without a signal in the process** (2026-11-12, `perfsamp`, board).
  - `pcsamp` (SIGPROF to each thread each 1 ms) did not end a run with `--load-state` (timeout). Cause not found.
  - `firmware/recomp/tools/pcsamp/perfsamp.c` attaches with `perf_event_open` (CPU cycles, 2000 samples for each second of work, PC and x30) to a running process.
    The run time does not change (88.61 ms against 88.30 ms). `pcsamp-sym.py` reads the output. The board has no `perf` program, but the PMU works.
  - A build with `-gline-tables-only` has the same `.text` and the same addresses. `llvm-symbolizer --inlining` on it gives the inlined helper of each sample.
  - Fight, program v6: the VU1 programs have 75 % of the vector-unit thread, VIF 12 %, the queue copy 3.5 %, the interpreter 2.7 %.
    In the VU1 programs: `vfix` 22 %, `vitof` 11 %, `vu::div` 8 %, `flags_n` 5.6 %, `clip_value` 4.4 %.
    Emulation thread: EE code 33 %, VU0 macro operations 28.5 %, IOP 16.7 %.

- **K142 ITOF, CLIP and DIV of the compiled VU programs in fewer cycles, with the same bits** (2026-11-12, fork, board and host).
  - `vitof` (AArch64): CLZ keeps the 24 highest bits of the absolute value, then the conversion is exact (cut toward zero). No branch. Before: a slow path for |x| ≥ 2^24, which the fight takes often.
  - `clip_value`: the three lanes in one vector, not a loop. `fp::div`: a float division of the two mantissas (exponent 127) and a correction with a fused multiply-add, not a double division.
    A float division of the full values failed. With small exponents the rest underflows and the correction does not occur (3.8 M of 268 M cases).
  - Test `ps2vfixtest`: `vitof` on all 2^32 inputs for each fraction, `clip_value` and `fp::div` on edge and random floats. Host (SSE4.1) and board (A53, NEON): PASS.
  - Fight: 88.30 ms to 86.36 ms for each frame, vector units 87.34 ms to 84.86 ms (8 of 8 pictures equal).

- **K143 The VU0 macro operations are slow through their exact rules, not through the call** (2026-11-12, fork `ec7b21f`, board).
  - The emulation thread of the fight has 28.5 % in the VU0 macro operations (K141). `addbc` has 132 A53 instructions. About 84 are for the exact
    add of `ps2::fp` (flush, compare of the magnitudes, cut to the guard bit, pack with the limits). About 40 are for the MAC and status flags, and about 8 for `dest` at run time.
  - F1, the macro operations inline at the 17000 places (`PS2_VU_MACRO_OP` always_inline): `.text` +4.7 MB. Emulation 55.19 ms to 56.86 ms, slower (instruction cache).
  - F2, the float unit for the mantissas with a correction (FMA for the product, Fast2Sum for the sum), is bit-equal. Test: `ps2vumacrotest` with 1.2 G random pairs, 8 of 8 pictures.
    But emulation 55.19 ms to 56.46 ms (slower). The work around the float step stays (84 instructions). The chain of fmul, fmla, fadd and fsub has a long latency on the in-order A53.
  - Both changes are not in the fork. Rule: count the instructions of the parts before a change of the arithmetic. A gain needs fewer flag computations
    (flags only where an instruction reads them, the sticky bits of the status stay) or fewer macro operations.

- **K144 GoW2 never reads the flags of the VU0 macro operations** (2026-11-12, fork `0579f71`, board).
  - The EE code of GoW2 has no CFC2 of the registers 16 to 18 and no VCALLMS. The record run found no VU0 microprogram (`games/gow2/vu0` is empty).
  - `PS2_VU0_MACRO_FLAGS=0` stops the MAC and status flags of the macro operations (about 40 of 132 instructions). CFC2 of 16 or 17 and `vu::run(0, …)` turn them on again with a line `[vu0] PS2_VU0_MACRO_FLAGS=0, but the game reads the flags`.
  - Fight: emulation 55.47 ms to 51.39 ms for each frame (the same program with the flags on and off). 8 of 8 pictures equal, no `[vu0]` line.
  - Rule: give `PS2_VU0_MACRO_FLAGS=0` to the board runs of GoW2. A new game needs the check of its readers first.

- **K147 vfix of a value with known bits is not necessary** (2026-11-12, fork `c366108`, generator "vurecomp 7", board).
  - The compiled VU1 programs keep a shadow of each vector register that an arithmetic instruction reads: the value after `vfix`.
    vurecomp 6 made the shadow with `vfix` after each write, also where the bits are known.
  - vurecomp 7: ITOF gives a zero or a normal number, thus its result is its own shadow. Q, I, MFIR and MFP use `sfix` of one lane and a splat (the compiler folds `sfix` of a LOI constant). MOVE and MR32 copy the shadow of the source.
  - Static count in the 609 GoW2 programs: 16256 `vfix` to 11678. `ps2vfixtest` checks `sfix` and `vfix(vitof)` on all 2^32 inputs (x86-64 and board A53 PASS).
  - Fight, bitstream S8d: vector units 84.84 ms to 83.08 ms for each frame. Frame 85.80 ms to 84.60 ms, with 8 of 8 pictures equal to the run before.
  - The MAC and status flags are only in the 118 of 1219 functions that read them. A finer liveness of the flags gives little.
  - The remaining `vfix` are after loads (LQ), FTOI, MAX and MINI and at the entry of a program. They are necessary.

- **K148 VIF1 on its own thread takes 6 ms off the vector-unit thread** (2026-11-12, fork `38b529e`, board).
  - `PS2_VIF_THREAD=1`: a VIF thread runs VIF1 on the messages of the emulation thread. UNPACK writes its own copy of the VU1 data memory.
    The written qwords, MPG, MSCAL and MSCNT, DIRECT and MSKPATH3 go in their sequence to the vector-unit thread (ring `vu2`). The written qwords have the address pattern of the write cycle and the lane mask (the format of `vu1fpga::data`).
  - All other messages also go through `vu2`. Thus the order of the GIF data (DIRECT, XGKICK, PATH3) and of the fences stays the same.
  - The vector-unit thread only copies the qwords into the VU1 memory and runs the programs. MSCNT reads TPC on the vector-unit thread.
  - Host (x86-64, fight 8900 to 11300): 8 of 8 pictures equal to the run without the thread. Board, S8d: vector units 83.08 ms to 76.91 ms, frame 84.60 ms to 81.15 ms. 8 of 8 pictures equal.
  - The VIF thread needs 22.31 ms (two copies of each qword: the stage and the ring). The emulation thread goes from 51.58 ms to 54.17 ms (4 threads on 4 A53 cores).
  - Two host runs at the same time with the GPU GS lost the Vulkan device (crash of one run, wrong pictures in the other). Rule: run one host picture test at a time.

## 17. Vector units

- **K103 The runtime has two VU float rule sets** (2026-11-10, `vu_fmac`).
  - `vurecomp` uses `ps2::vuops` for VU1 programs: x86 float (round to nearest) with the fix rule on each input and output.
  - It uses `ps2::fp` for VU0 programs. The micro interpreter `vu_micro.cpp` uses `ps2::fp` for both units.
  - `ps2::fp` cuts toward zero with 1 guard bit, and overflow gives 0x7FFFFFFF with the sign.
  - MAX and MINI also differ: `vuops` makes -0 equal to +0, `ps2::fp` puts -0 below +0.
  - Rule: a VU1 core in the FPGA must select the rule set of the code that it replaces. `vu_fmac` has the generic EXACT.

- **K106 EFU: o_busy must include the clock of o_done** (2026-11-11, `vu_efu`, `vu_lower`).
  - `vu_lower` writes P at the end of the clock with `o_done`. A MFP in that clock read the old P (8 of 200 programs failed).
  - Fix: `o_busy` of `vu_efu` is 1 also in the clock of `o_done`.
  - The generator of `vu1_vectors` made no MFP before the fix of `lower_plain` (the default branch was not reachable). A test of P needs MFP.

- **K107 vu1_core has no pipeline for decode and issue** (2026-11-11, OOC implementation).
  - Rule: add a fetch register and a decode register before the integration in `gs_top`.

- **K113 GoW2 runs about 0.75 M VU1 pairs for each frame** (2026-11-11, x86-64 host run, PLAN_PERFORMANCE).
  - Rule: an FPGA VU1 helps only below about 49 ns for each pair. At 200 MHz that is about 10 clocks for each pair. `vu1_core` on 2026-11-11: 4.5 clocks at 58.3 MHz (77 ns). Replaced by K149 (fight: about 2.1 M pairs for each frame) and K170 (1.485 clocks for each pair at 150 MHz).

- **K114 vu1_core is tested with other float rules than the GoW2 programs** (2026-11-11, `vu1_core.vhd`, `vu1_core_tb.vhd`).
  - The default of `vu1_core` is EXACT = true (`ps2::fp`, the interpreter). `vu1_core_tb` sets EXACT = true. The compiled VU1 programs use `ps2::vuops` (K103).
  - With EXACT = false `vu_fmac` needs 22 clocks (FAST 18) in place of 4. K149 gives the clocks for each pair with EXACT = false (2.47, LEAN).
  - Rule: decide the rules of the FPGA VU1 before the integration. Test the core with the same rules as the compiled programs.

- **K133 A VU1 port that stops the ring makes the frame slower** (2026-11-12, bitstreams VU1a and VU1b, sim, route, board). The port stops the ring until the GS has the PATH1 data.
  - `vu1_port` takes the commands CODE, DATA and RUN out of the GIF ring. `PS2_VU1_FPGA=1` sends them. The pictures and the pair count
    (289093653 pairs in 401 frames) are equal to the host.
  - First port: after each RUN the ring waited until `gs_core` had all PATH1 data. VU1 and the GS worked in sequence.
    Title menu 81.86 ms against 42.56 ms with VU1 on the CPU. Fight 223.46 ms against 91.33 ms.
  - Second port: the commands do not wait for `gs_core`. Only a ring tag that is not a command waits until the commands before it are complete
    and the PATH1 FIFO (2048 quadwords) is empty.
  - Result of the second port (VU1c, fight): 182.81 ms for each frame, the GS is busy in 54.3 % of the clocks. Thus `vu1_core` at 75 MHz is the limit.
    It is slower than the A53 with the compiled programs (91.33 ms for each frame). VU1 in the FPGA needs a core that is about 10 times faster.
  - `o_busy` must not be 1 for an open packet that waits for ring data. If it is, the GIF idle value does not come after a GS reset in a packet.
  - Timing: 200 MHz and 100 MHz fail (WNS −1.120 ns and −1.672 ns, 88 % of the LUTs). 150 MHz and 75 MHz close (WNS +0.082 ns).
  - A state load changes the VU1 memories on the host only. The runtime must send the two memories to the unit again (`vu1fpga::resync`).

## 18. Performance of the complete system

The entries from K149 are in the sequence of the work. They name the bitstream and the fork commit of each result.

- **K149 vu1_core needs 2.47 clocks for each pair of the fight programs** (2026-11-12, sim, host record). The fight has about 2.1 M VU1 pairs for each frame.
  - Record: `PS2_VU_INTERPRET=1 PS2_VU_STATE=FILE,1000,699` from the fight state to frame 9500 (host). The text goes into `vu1_core_tb` with `-gEXACT=false -gLEAN=true -gRDY_PCT=100`.
  - The last records before the end of a host run are not complete (no K and m lines). Stop the run about 100 frames after the last record.
  - Result: 699 programs, 1070155 pairs in 2648035 clocks (2.47 clocks for each pair). 698 programs are equal. Program 392 gives −0 in place of +0 in two lanes of VF4.
  - Clocks for each pair: 1.00 issue, 0.78 upper hazard (LAT 7 of the LEAN unit), 0.17 flag words. Also 0.15 wait for Q, 0.13 lower hazard, 0.12 load (second clock), 0.12 XGKICK wait.
  - Host count: about 1400 VU1 calls for each fight frame, 1531 pairs for each call on average. Thus about 2.1 M pairs for each frame (Estimate). The 0.75 M of K113 is the title menu.
  - Thus `vu1_core` at 75 MHz needs about 70 ms for each fight frame. One pair in each clock at 150 MHz needs about 14 ms.
  - A bitstream with VU1 closes timing only with `GS_MHZ=150`. The GS then needs about 97 ms for the 14.6 M clocks of a fight frame (73 ms at 200 MHz with S8c).
  - Rule: VU1 in the FPGA helps only with three conditions. It needs its own clock (GS at 200 MHz) and a core near one pair in each clock at 150 MHz. It also needs free LUTs (candidate H).

- **K150 The flags of the compiled VU1 programs cost less than their instruction count shows** (2026-11-13, fork `1f9acd3`, generator "vurecomp 8", board).
  - A program without a flag reader computed no flags already (vurecomp 7). Thus the flags of a program are not live at its end. vurecomp 8 uses this also for the programs with a reader.
  - A program that reads the status (FSAND, FSEQ, FSOR, FSSET) still computes all flags. GoW2 has no such program.
  - Static count in the 609 GoW2 programs: 2550 flag writers to 928. The two hot fight programs: 73 to 23 and 44 to 11.
  - Fight, bitstream S8d, VIF thread, 8 of 8 pictures equal (board and host). Vector units 76.91 ms to 76.10 ms, frame 81.15 ms to 80.78 ms.
  - The gain is about 15 % of the estimate. Rule: measure the time of a code part (for example with a build that removes it) before a large estimate from a static count.

- **K151 The own word rule for sprites moves the clocks to the tile path** (2026-11-13, `gs_core`, bitstream S8e, board).
  - Host count (`ps2gsreplay` with `PS2_GS_OVLSTAT=1`, 20 fight frames): about 0.91 M pixels for each frame go through the overlap rule. Only about 65 k of them have a true dependency.
    About 0.69 M are nearest sprites that read only their own frame word (texture and frame PSMCT16 or PSMCT16S, or PSMT8H on PSMCT32).
  - Candidate I1: the own word rule of `p_dg` also accepts a SPRITE and the pairs PSMCT16/PSMCT16 and PSMCT16S/PSMCT16S. `core_random` bit 13 sends one sprite in 3 cases.
  - Board, fight, the same program c3: GS busy 14.340 M to 14.159 M clocks for each frame. The overlap class goes from 2.627 M to 2.044 M, but the tile classes get +0.40 M. Frame 80.78 ms to 79.72 ms. 8 of 8 pictures equal.
  - S8e has a WNS of −1.276 ns at 200 MHz (18609 failing endpoints, 87 % of the delay is in the routes). The pictures are correct, but S8e is a measurement bitstream only.
  - Rule: the board run with `PS2_GS_FPGA_SHOW=none` (no DRM live output) is necessary when an HDMI monitor is connected. Else the page flip can stop the run ("DRM wait for the flip: no event").

- **K152 Without the HDMI input the design has 18000 LUTs more and almost closes timing** (2026-11-13, `zcu106_hdmi_gs.tcl` section 6, bitstream S8f, route and board).
  - `GS_NO_RX=1` deletes `hdmi_rx` and `frmbuf_wr` from the block design of the base system. The masters of `axi_lite_sc` are connected again without gaps, and the addresses stay the same.
  - The DTB must agree: `GS_NO_RX=1 build-gs-dtb.sh` applies `zcu106-hdmi-gs-norx.dtso`. It disables `hdmi_rx`, `frmbuf_wr` and `/vcap_hdmi_rx`. A driver that reads a missing AXI slave stops the kernel.
  - Route with the HDL of S8e: 178885 to 160948 LUTs, WNS −1.276 ns to −0.134 ns (700 failing endpoints). The worst paths of S8e had 87 % routing delay (congestion).
  - Board: boot through entry 8 PASS, fight 79.69 ms, 8 of 8 pictures equal to S8e.
  - Rule: build the bitstreams of the GS with `GS_NO_RX=1`. Copy the DTB of the same `GS_NO_RX` value to TFTP together with the bitstream.

- **K153 Most stall clocks of `vu1_core` come from ACC chains, flag words and stores during XGKICK** (2026-11-13, sim, OOC, PLAN_PERFORMANCE D.1 to D.7). They do not come from the register latency.
  - Method: `vu1_core_tb -gTRACE=<file>` writes the address of each issued pair and one letter for each clock without an issue.
    `firmware/recomp/tools/vu1model/vu1model.py <vectors> <trace>` replays the pairs with other latencies. The model gave 2.454 clocks for each pair, the sim 2.474.
  - Record of the fight again: `PS2_VU_INTERPRET=1 PS2_VU_STATE=<file>,1000,699 ps2run ... --frames 9620 --load-state sbp/s8900.state` (host, about 3 minutes, 74 MB). The sim with nvc needs 44 s.
  - Causes (clocks for each pair, base 2.474): upper unit 0.927. Of it, about 0.74 come from MADD and MSUB after a word that writes ACC. Other causes: flag words 0.169, stores during an XGKICK 0.124, lower hazard 0.129, second clock of a load 0.121.
    With an ACC distance of 1, the model removes 0.86 of the 0.91 upper clocks. With a register distance of 3 and the ACC distance of 4, it removes only 0.14.
  - D.1: bypass of the adder result (before the last stage) to the ACC read of `vu_fmac` (LEAN). ACC distance 4 to 3: 2.474 to 2.252 clocks for each pair.
  - D.2: `vu_xgkick` knows the end of the packet after the tag with EOP. A store waits only while the packet can still read its qword (`o_prot`).
    The time moved to the end of the program (`o_done` waits for the packet). Thus `vu1_port` starts the next command at `o_ended`, and a DATA quadword waits for `o_h_prot`.
    Clocks to the ends of the programs: 2.130 for each pair.
  - D.3: a flag word waits only for the events that can change its lookup. The rules: no FSSET or FCSET waits, each waiting event has ts + 4 > t, the found entry stays in the ring of 8. 2.130 to 2.018 clocks for each pair. FCGET waits 0.9 clocks in place of 7.8.
    Mutants: without the FSSET and age rules 40 and 59 errors in 2000 random programs. With ts + 5 in place of ts + 4: 144 and 164 errors, 31516 errors in the fight.
  - D.6: the cycle model of `vu_flags` was a chain of 32 compares (50 logic levels). Now the states are thermometer codes, and the decode register has masks of the 128 lanes.
    `vu_efu` takes 2 clocks for each fp step, the divide unit has a first clock `D_INIT`. OOC of `vu1_core` at 150 MHz: WNS −3.280 ns to +0.474 ns (fmax 161.5 MHz), 30392 to 26571 LUTs.
  - The other paths of the first OOC run (issue path −0.833 ns, fetch −0.808 ns) closed without a change. The congestion of `vu_flags` made them long.
  - D.5: the write-back of `vu_upper` has a bypass to the operands (function `rdb`). A source with one pending write in its write-back clock does not wait. 2.018 to 1.970 clocks for each pair.
  - D.7: a VF load (LQ, LQI, LQD) writes its register one clock after the issue, and the next pair issues in that clock. `vu_lower` gives the target on `o_ld_reg`.
    An upper word that reads or writes it waits (`i_ld_wait` of `vu_upper`). A lower word waits if it reads or writes it, or if it writes a VF register (one write port). 1.970 to 1.891 clocks for each pair.
  - VHDL rule: a `process (all)` is sensitive only to the signals that it reads directly. An impure function in the architecture can read other signals, and the process does not wake up when they change.
    The simulation then differs from the synthesis. The first D.5 version gave 22770 errors in the fight. Use pure functions with parameters (`rdb` in `vu_upper`, `bvi` in `vu_lower`).
  - Checks: the 699 fight programs (one known difference, program 392, K149) and 4000 random programs of `vu1_vectors` (EXACT). Also `vu1_port_tb` with clocks that are not related (150 MHz and 250 MHz against 200 MHz).

- **K154 With `GS_VU1=1`, the GS clock of 200 MHz does not close: the routing congestion makes the texture cache paths long** (2026-11-13, route report).
  - Build: the values of `PLAN_PERFORMANCE.md` section 3.2 with `GS_NO_RX=1`, and `GS_VU1=1 GS_MHZ=200 GS_VU_MHZ=150` (HDL before D.5 and D.7).
  - Placement: 186633 CLB LUTs (81.0 %). The router reports the congestion level 6 (global, short and timing).
  - After the routing: GS clock WNS −4.698 ns (35397 failing endpoints), VU clock WNS −0.595 ns. The worst path is in the tag cache of `gs_ttile` (`tcache`): 10 logic levels, 91 % of the delay is route.
  - The same build with `GS_MHZ=150 GS_VU_MHZ=150` and D.5, D.7: 187530 LUTs. The estimate before the routing was WNS +0.282 ns, after the routing GS clock −5.917 ns, VU clock −4.926 ns (93 % route).
    The router did not solve the congestion. VU1b (GS 150 MHz, VU 75 MHz, related clocks) closed the timing with 203297 LUTs.
  - Thus the VU1 bitstream uses `GS_MHZ=150` and a VU clock below 150 MHz. The fight then needs about 94 ms of GS time for each frame (14.16 M clocks, K152). A gain in the frame time needs less area or a GS of about 190 MHz.
  - Replaced by K162 and K165: with 2 texture lanes, the VU1 bitstreams close at GS 200 MHz and VU 150 MHz.
- **K155 VU1d: the pipelined `vu1_core` is correct on the board, and the GS clock of 150 MHz sets the frame time** (2026-11-13, bitstream VU1d, board).
  - Bitstream: `GS_VU1=1 GS_MHZ=150 GS_VU_MHZ=100` with D.1 to D.7 (K153). WNS +0.112 ns (GS clock), +0.615 ns (VU clock), 187082 LUTs.
  - Fight (`sbp/gamel.sh v1 vu/ps2run-c3 PS2_VU0_MACRO_FLAGS=0 PS2_VIF_THREAD=1 PS2_VU1_FPGA=1`, program deleted 2026-11-15): 8 of 8 pictures equal to h1 (S8f, VU1 on the CPU). 4561466 programs, 0 unknown words.
  - Frame time 133.21 ms (h1 79.69 ms). Vector-unit thread 23.65 ms (h1 76.12 ms). Emulation 52.27 ms, render 37.10 ms.
  - GS busy 76.5 % of the clocks at 150 MHz: about 15.3 M busy clocks for each frame. This is the same number as h1 at 200 MHz. Thus the GS needs about 102 ms for each frame at 150 MHz.
  - Rule: VU1 in the FPGA gives a gain only with the GS at 200 MHz and fewer GS clocks. The next steps were S9 (K156) and less area (K162).
- **K156 S9a: the tile chain lets a tile triangle start while the triangle before is in `gs_ttile` and `gs_tile`** (2026-11-13, dump analysis and simulation).
  - Dump analysis of fight frame 10500: 58187 of 60633 tile triangles (96 %) follow a tile triangle with the same context. The mean chain has 25 triangles. Most breaks come from a PRIM write.
  - Design (generic `CHAIN` of `gs_core`, build value `GS_TT_CHAIN=1`): after `ti_done` the tile state goes to `TT_CW` and not to the end of the primitive.
    In `TT_CW` the front end pops only vertex writes (XYZ2, XYZ3, RGBAQ, ST, UV, FOG, XYZF2, XYZF3). A triangle that is complete starts `gs_tri_dda` in tile mode without the check of `gs_tile`.
  - `gs_ttile` keeps a copy of the planes for the tiles in work (`pq_*`). It loads the copy when no group is in the evaluation stage. `o_cwait` holds the next start until the copy is loaded.
  - `gs_tile` stops a tile request if its address is equal to the address of a tile in work (tile FIFO and read FIFO). This is true only when the request reads the frame or Z buffer.
  - The chain ends when the head of the FIFO is not a vertex write, or when the FIFO and `gs_ttile` are empty. Then the primitive ends as before.
  - Simulation, fight frame 10500 (`core_stimulus` from the dump): 15517139 to 11704496 clocks (−3.81 M, −24.6 %). Tile path counter 8.87 M to 5.76 M. The memory is equal to the run without the chain.
  - `core_random`: 24 of 24 cases PASS with `CHAIN=true` (the loop `CORE_SPR_GEN` of `make sim`).
  - Pitfall: `gs_core_tb` had no generic `CHAIN`. nvc gave only the warning "generic value for CHAIN not used", and the first runs were runs without the chain. Check the warnings of each new generic.
  - Bitstream S9a (values of S8f and `GS_TT_CHAIN=1`): 162906 LUTs (S8f 160948, +1958), WNS −0.130 ns at 200 MHz (S8f −0.134 ns). A measurement bitstream.
  - Board, fight (`sbp/gamel.sh s9 vu/ps2run-c3 PS2_VU0_MACRO_FLAGS=0 PS2_VIF_THREAD=1`, program deleted 2026-11-15): 8 of 8 pictures equal to h1 (S8f).
    GS busy 14.169 M to 10.809 M clocks for each frame (counter sum of the run, 2399 frames). Tile class 8.535 M to 5.857 M.
  - Frame 79.69 ms to 76.58 ms. Vector units 76.51 ms, emulation 54.12 ms, render 35.99 ms (39.42 ms). The vector-unit thread sets the frame time. The GS needs about 54 ms.
- **K157 Profile of the emulation thread after S9a** (2026-11-13, `perfsamp`, board). EE code 20 ms, VU0 macro operations 13 ms, the IOP 7.5 ms, the copies for the other threads 8 ms.
  - Run and table: `PLAN_PERFORMANCE.md` section 5.5. The emulation thread has 54.53 ms of work for each frame.
  - The IOP runs in an interpreter (`iop::execute`, 4.2 ms). The SPU2 job of the IOP kernel needs 2.1 ms also with `PS2_AUDIO_ALSA=0`.
  - With `PS2_VIF_THREAD=1` the emulation thread copies each VIF1 word into the queue (`transfer_words`, `kVif1`) and decodes the VIF1 stream a second time (`shadow`). Together about 8 ms.
  - The decode of the copy (`vif::run`, 2.6 ms) has no hot place. The frame has about 27600 VIF1 commands (8300 of them NOP), with about 110 A53 clocks for each command.
  - Ring size test (binary r1 with a test value `PS2_VU_RING_KB`, not in the fork). The frame time is 76.42 ms with 32 MB and 81.24 ms with 4 MB.
    It is 85.57 ms with 1 MB and 105.21 ms with 512 KB. The emulation thread stays between 54.0 ms and 55.2 ms for each frame.
  - Thus the cost of the copy is the move of the data, not the cache misses of the large ring. A smaller ring only adds waits. A gain needs fewer copies (a change of the thread design), not a smaller ring.
- **K158 The VU0 macro add and mul can use the float unit of the A53** (2026-11-13, fork e6c5104, board). It uses round toward zero and flush to zero.
  - The PS2 rule: the exponent difference d cuts the smaller operand. `cut()` clears its d − 1 low bits (all bits for d ≥ 25). The result rounds toward zero. A denormal is 0.
  - The A53 gives the same bits with FPCR RZ and FZ (`old | 1 << 24 | 3 << 22`) after the cut. Two `msr` instructions set and restore FPCR around the operation. The `"+w"` operands keep the float operation between them. One `msr` costs about 3 ns.
  - The fast path does not cover these cases: an exponent of 254 or more (add). Also an exponent of 255 or a sum of the product exponents of 381 or more (mul). These cases use the old exact functions (`add4_exact`, `mul4_exact`). `sub4` is `add4` with the sign of b inverted.
  - `ps2vumacrotest` on the A53: 2.81 M special values, 150 M random pairs, 6.25 M macro instructions. The test compares with the scalar reference and the MAC flags: PASS, 0 different.
  - Board, fight (program m1, bitstream S9a, `PS2_VU0_MACRO_FLAGS=0 PS2_VIF_THREAD=1`): emulation thread 54.12 ms to 51.17 ms (−2.95 ms) for each frame. 8 of 8 pictures equal. The frame stays at 76.66 ms: the vector-unit thread (76.60 ms) sets it.
  - A correction after the float operation (a variant without the FPCR change) gave no gain.
- **K159 S9b: the setup pipe of `gs_tri_dda` needs the end of the setup of the triangle before (`o_qok`)** (2026-11-13, simulation, board).
  - S9b (`GS_TT_PIPE=1`): a triangle of the chain that the core decides in TT_RUN gives a queued start of `gs_tri_dda` (`tt_pre`). Its setup runs while the triangle before rasters. The front plane registers keep the planes of the triangle in the raster stage.
  - Fault of the first S9b: a queued start before the end of the setup of the triangle before stopped the front copy (`fv` stayed '0'). Then the raster stage gave no record and no `o_done`. The GS stopped for all time.
  - Board, first bitstream S9b (WNS −0.280 ns, 163505 LUTs): "write into the GIF ring: timeout" at the first frame after the saved state. Result FAIL.
  - Simulation, window 45 % to 47 % of fight frame 10500 (K160): S9a PASS, S9b and S9c "FAIL: time limit". `core_random` (24 cases) did not find the fault: its triangles do not come fast enough.
  - Fix: `gs_tri_dda` gives `o_qok` ('1' when the front has the planes of the triangle in the raster stage and no triangle waits). `tt_pre` needs `d_qok = '1'`. A decided triangle waits (`tt_cp`) and starts with `tt_pre` when `d_qok` comes before `ti_done`, else in TT_CW as in S9a. An assertion in `gs_tri_dda` stops the simulation at a queued start without `o_qok`.
  - After the fix: window 45 % to 47 % with S9a, S9b and S9b + S9c: memory equal, no time limit. `core_random` with `CHAIN` and `TT_PIPE`: 24 of 24 PASS.
  - The probe T trace of the window: 150 of 236 tile triangles take the queued start. Clocks of the chains: S9a 39499, S9b + S9c 37257 (−5.7 %). The full window: 322588 to 320355 clocks.
  - Window 45 % to 50 % (1536 tile triangles, 526 of them with 1 to 3 records): S9a 1406594, S9b 1388466 clocks (−1.3 %), memory equal. Clocks of the chains 312360 to 293985 (−5.9 %). 1022 triangles take the queued start.
  - Window 45 % to 50 % with 2 texture lanes in place of 4 (S9b): 1404103 clocks (+1.1 %), memory equal. `gs_ttile` has about 55.7 k LUTs with 4 lanes. Thus 2 lanes free much area for VU1 at a small cost.
  - The chains are only about 21 % of the clocks of the window. Thus a gain in the chain gives a small gain for the frame. On the board the vector-unit thread sets the frame (K156), not the GS.
  - Most triangles of the fight have 1 to 3 records. For them the setup (41 clocks) sets the rate: about 45 clocks for each triangle, also with the queue. Large triangles start their first record 16 to 22 clocks after `ti_done` of the triangle before.
  - S9c (copy of the planes 3 clocks after the last group instead of 32) gave +5 clocks in the window. S9c stays out of the repository.
  - Board, bitstream S9b with the fix (WNS −0.411 ns, 163493 LUTs, a measurement bitstream). Fight with program m1: PASS, 8 of 8 pictures equal to S9a.
    GS busy 10.809 M to 10.345 M clocks for each frame (−4.3 %, counter sum of 2399 frames). Tile class 5.857 M to 5.399 M (−7.8 %). Frame 76.72 ms: the vector-unit thread (76.61 ms) sets it.
- **K160 A window of a frame and a cycle model replace the full frame in the daily work** (2026-11-13, `stimslice.py`, `ttmodel.py`).
  - The full fight frame 10500 takes about 60 min in nvc (11.70 M clocks, about 3.3 k clocks/s). `core_random` does not show the load of a game (K159).
  - `firmware/recomp/tools/stimslice/stimslice.py <in> <out> <start %> <end %> [noimage]` writes a window of a stimulus. Before the window it removes the kicks. With `noimage` it also removes the IMAGE packets and the A+D writes of TRXDIR and HWREG.
  - The IMAGE transfers cost most of the clocks of a prefix without kicks. A 10 % prefix needs 647 k clocks (171 s), with `noimage` 56 k clocks (15 s).
  - Without draws in the prefix, the frame buffer and the Z buffer are empty. Then the window writes no pixel (dest alpha or Z test). Give the memory of the frame at the window start with the new generic `MEMIN` of `gs_core_tb`. Make the memory file once with the first part of the frame. This window is 0 % to 45 % (2.64 M clocks, 918 s).
  - Times with `MEMIN`: window 45 % to 47 % in about 100 s (322 k clocks). Window 45 % to 50 % in about 7 min (1.41 M clocks). Run the variants in parallel.
  - Probe T: the generic `PROBE_T` of `gs_core_tb` (and of `gs_core`, simulation only) gives the file of a trace with one line for each tile triangle.
  - `firmware/recomp/tools/ttmodel/ttmodel.py <probe_t.txt>` replays the tile triangles of a probe T trace with the rules of S9a or S9b and a changed setup length. The raster time of each triangle comes from the trace.
  - Accuracy on its own trace: S9a 39521 against 39499 clocks (+0.1 %), S9b + S9c 36765 against 37257 (−1.3 %). From the trace of the other design the error is up to 5 %.
  - Window 45 % to 50 %: S9a 306512 against 312360 (−1.9 %), S9b 283425 against 293985 (−3.6 %). The model gives a gain of S9b of −9.9 %, the simulation −5.9 %. Divide a gain of the model by about 1.6.
  - Model, window 45 % to 50 %, trace of S9b: setup 41 to 25 clocks gives −5.4 % of the chain clocks. With the factor this is about −3.4 %. Setup 41 to 17 clocks gives −7.3 %. A setup pipe with a start each 12 clocks and the setup of 41 clocks: −2.5 %.
- **K161 The channel shuffle sprites of GoW2 took the overlap mode without a need: the shifted rectangle rule removes it** (2026-11-13, frame window, probe S).
  - Probe S (scratch) writes one line for each textured primitive with the result of the overlap rule. Window 48.25 % to 48.35 % of fight frame 10500: 32 sprites with the overlap mode take 681 k of 1.07 M clocks. That is about 21.3 k clocks each, 3 clocks for each pixel.
  - The sprites: PSMCT16, 8 pixels wide, prim 0x316, FST 1. XY (8, 0) to (16, 895.44), UV (0.5, 0.5) to (8.5, 895.94). The texture is the frame (TBP0 = 32 * FBP, TBW = FBW, TPSM = FPSM), nearest filter, ZMSK 1.
  - Each sprite reads the 8 columns at its left and writes 8 other columns. The texel rectangle and the pixel rectangle do not intersect, but they share the pages. Thus the page rule of the overlap mode is true.
  - First try, `OVL_RECT` without the new rule: the pages of the sprite rectangle (not of the scissor rectangle). Also a 2D test of the page rows and columns. The window: memory equal, clocks equal. Each sprite has the texture pages equal to the frame pages.
  - Shifted rectangle rule (generic `OVL_RECT` with `SPR_FIXED`, part of the own word rule in `gs_core`). A SPRITE can have U − X and V − Y the same at its two vertices.
    Then it reads the texel (x + sx, y + sy) for the pixel (x, y). Here sx = floor((U − X) / 16) and sy = floor((V − Y) / 16).
  - Condition A: the shifted rectangle and the pixel rectangle do not intersect. Condition B: the texels stay in 0 to 2^TW − 1 and 0 to 2^TH − 1.
    With A and B, no pixel reads a value that the sprite writes.
    The formats are PSMCT32, PSMCT24, PSMCT16 or PSMCT16S with TPSM = FPSM. Two pixels of a 16-bit format can share a word, but each pixel writes only its own bits (K151).
  - Window 48.25 % to 48.35 % (`MEMIN` at 45 %): 1070026 to 808800 clocks (−24.4 %), memory equal, the 32 sprites have no overlap mode.
  - `make test`: PASS. `CORE_SPR_GEN` of `make sim` has `-gOVL_RECT=true` now. Build value `GS_OVL_RECT=1`.
- **K162 VU2 (VU1 in the FPGA, GS 200 MHz): the VU clock of 100 MHz sets the frame time** (2026-11-13, bitstream VU2, board). The GS does not set it.
  - Bitstream VU2: the values of S9b with `GS_TT_LANES=2 GS_VU1=1 GS_MHZ=200 GS_VU_MHZ=100`. 160913 LUTs (69.8 %, VU1d 81.2 %). WNS −0.111 ns (GS clock, 272 endpoints), +1.182 ns (VU clock).
  - Fight (`sbp/gamel.sh vu2 vu/ps2run-m1 PS2_VU0_MACRO_FLAGS=0 PS2_VIF_THREAD=1 PS2_VU1_FPGA=1`, program deleted 2026-11-15): 8 of 8 pictures equal to S9. Frame 113.68 ms (S9b with VU1 on the CPU 76.72 ms, VU1d 133.21 ms).
    GS busy 10.955 M clocks for each frame (54.8 ms at 200 MHz), 51 % of the clocks. Threads: emulation 49.74 ms, vector units 23.97 ms, render 33.63 ms.
  - `PS2_GS_FPGA_VERBOSE=1`, mean of 1700 vsyncs: 83.9 ms from vsync to vsync. Of it, 76.5 ms are in the ring writes (the render thread waits for space). The drain at the vsync takes 30.5 ms.
    Thus the ring reader (`vu1_port` and `gs_core`) is the limit.
  - `VU1_PAIRS` wraps at 32 bits: a run (2399 frames, 4561466 programs) gives 4279649650 + 2^32 pairs. That is about 3.57 M pairs for each frame (1880 for each program).
    With 1.891 clocks for each pair (K153) VU1 needs about 6.75 M VU clocks (67 ms at 100 MHz) for each frame (Estimate). The GS needs 55 ms. The two overlap only in part.
  - Commands for each frame: about 1900 RUN, 11100 DATA, 426 k quadwords. About 370 tags that are not commands (PATH2 and PATH3) wait each for the end of all commands before them.
  - Rule: with VU1 in the FPGA, the VU clock is the first lever. Then the overlap of VU1 and the GS (DATA during RUN, fewer waits of the other tags).
- **K163 A ring packet that is not a VU1 command waited until gs_core had all PATH1 packets** (2026-11-13, `vu1_port`, sim). VU1 stopped at each of these packets.
  - Old rule of `vu1_port`: a tag of the ring that is not a command goes to `gs_core` only under three conditions. No command is in the unit, no program runs and the PATH1 FIFO (2048 quadwords) is empty.
    The commands after the tag wait behind it in the ring. Thus VU1 stops while `gs_core` draws the content of the PATH1 FIFO, and `gs_core` stops while VU1 makes the next packets.
  - The fight has about 370 of these packets for each frame (PATH2 and PATH3, K162). VU1 (about 67 ms) and the GS (55 ms) gave a frame of 113.68 ms.
  - New rule: the ring packet goes through the command FIFO as the internal command PASS (op 4, the number of quadwords with the tag). The executor writes its quadwords into the PATH1 FIFO after the last XGKICK packet (v_xkb = 0), with a path bit.
    The order stays the order of the ring. VU1 continues with the next command at once.
  - Pitfall of the first version: `g_rdy` was 0 in the state `X_PASS`. An XGKICK packet that was not complete then waited for the FIFO, and `X_PASS` waited for the packet (deadlock, all 7 configurations of `vu1_port_tb`).
  - `vu1_port_tb`: 7 of 7 configurations PASS (related clocks and clocks that are not related), the negative control fails as required.
- **K164 The IOP interpreter time does not follow the number of IOP instructions** (2026-11-13, board, program e2 and test programs).
  - `PS2_IOP_LOAD=1`, fight: the interpreter needs 4.8 ms to 6.9 ms for each frame. This is for only 72 k to 107 k IOP cycles (about 60 ns for each instruction). The emulation thread calls the IOP about 300 times for each frame.
  - PC histogram (test program, not in the fork): one function of the SPU2 driver at 0x4592C is 33 % of the IOP instructions. It finds the first set bit at an index of a1 to 47 in two words of 24 bits, with 19 instructions for each bit.
  - Test: native code for this function with the same registers and the same instruction count. The EE cycles at the end are equal (55545375724), and 8 of 8 pictures are equal. The interpreter time changed by only 0.08 ms for each frame. Thus the cost is the call overhead and the cold caches of the slices, not the instructions. The change is not in the fork.
  - `iop::kernel::switch_pending` inline (fork d1ce90f): emulation thread 49.74 ms to 49.42 ms (the estimate was 1.3 ms). 8 of 8 pictures equal.
  - Rule: before a change of the IOP interpreter, measure the time with the change and without it. A gain needs fewer IOP slices or an IOP in its own thread (PLAN_PERFORMANCE 10.1 E9).
- **K165 VU4 (VU clock 150 MHz, K161, K163): frame 113.68 ms to 84.61 ms** (2026-11-13, bitstream VU4, board). The drain at the vsync is not the limit.
  - Bitstream VU4: the values of VU2 with `GS_VU_MHZ=150 GS_OVL_RECT=1` and the PASS command of K163. 161852 LUTs (70.3 %). WNS −0.258 ns (GS clock, 1076 endpoints), −0.084 ns (VU clock).
  - Fight (`sbp/run1.sh vu4 vu/ps2run-e10 ... PS2_VU1_FPGA=1`, program deleted 2026-11-15): 84.61 ms for each frame, 8 of 8 pictures equal, EE cycles equal. Ring writes 52.3 ms, drain 25.2 ms for each vsync.
  - GS counters for each frame: busy 10.955 M to 10.341 M. Overlap class 2.063 M to 0.720 M (K161 on the board). GS busy is 61 % of the clocks.
  - Test program without the drain at the vsync (`PS2_GS_FPGA_NODRAIN`, not in the fork): 84.28 ms. The ring writes take the time. Thus the throughput of the FPGA path (`vu1_port`, `gs_core`) is the limit, not the drain.
  - VU1 (about 45 ms at 150 MHz, Estimate) and the GS (52 ms) together give 84 ms: they overlap only in part. The counters VU1_ACT, VU1_BOTH and VU1_XSTALL (0x0DC to 0x0E4 of `gs_regs`) measure the overlap.
  - Full fight frame 10500 in the simulation (S9b, `OVL_RECT`, 2 texture lanes): 11149022 clocks. Tile chains 4.79 M clocks (48878 triangles, 97.9 clocks each). `ttmodel`: setup 41 to 25 clocks −0.51 M (with the factor of K160 about −0.32 M).
- **K166 VU5: VU1 is in work in 91 % of the clocks. It waits 17 ms of each frame for the full PATH1 FIFO** (2026-11-13, bitstream VU5, board).
  - Bitstream VU5: VU4 and the counters VU1_ACT, VU1_BOTH, VU1_XSTALL (`gs_regs` 0x0DC to 0x0E4). WNS −0.503 ns (GS clock), −0.389 ns (VU clock). Fight: 84.59 ms, 8 of 8 pictures equal.
  - `sbp/cnt.py` samples the 6 VU1 registers after the 16 GS counters. Sums for each frame (GS clocks at 200 MHz): clocks 16.64 M, GS busy 10.33 M, VU1_ACT 15.16 M. Also VU1_BOTH 9.97 M, VU1_XSTALL 3.42 M, VU1 pairs 3.53 M.
  - VU1 without the waits for the FIFO: 11.74 M clocks (58.7 ms). The GS needs 51.7 ms of each frame. Thus VU1 is the limit. In 17 ms of each frame VU1 waits for the GS, although the GS is busy in only 62 % of the clocks.
  - The VU1 work (58.7 ms) is more than the estimate from the pairs. Estimate: 3.53 M pairs × 1.891 clocks at 150 MHz = 44.5 ms. DATA (426 k quadwords) explains about 2.8 ms.
  - DATA during RUN (as the VIF of the PS2) is not simple. The host port of the data memory uses the store path of `vu_lower` (`vu_lower.vhd` line 627). A host write is possible only in a clock without an issue. Not done.
  - The next step was a deeper PATH1 FIFO (generic `VU_PF_LOG2`, build value `GS_VU_PF_LOG2`, K167), so that VU1 can work ahead while the GS draws.
- **K167 VU6: a PATH1 FIFO of 16 k quadwords gives a frame of 80.02 ms** (2026-11-14, bitstream VU6, board).
  - Bitstream VU6: VU5 with `GS_VU_PF_LOG2=14` (FIFO of 2 ** 14 quadwords in place of 2 ** 11). Block RAM 270 of 312 tiles (86.5 %). WNS −0.268 ns (GS clock), −0.537 ns (VU clock).
  - Fight (`sbp/run1.sh vu6 vu/ps2run-e2 ...`, program deleted 2026-11-15): 84.59 ms to 80.02 ms for each frame. 8 of 8 pictures equal, EE cycles equal (55545375724). Ring writes 48.5 ms, drain 24.4 ms for each vsync.
  - Counter sums (whole run, for each of 2399 frames): VU1_XSTALL 3.42 M to 2.04 M. GS busy 10.33 M to 10.09 M.
  - A deeper FIFO on the chip is not possible (block RAM). VU1 is still the limit: the next lever is the number of VU clocks for each pair.
- **K168 VU1 is in work almost only with programs. It does not wait for the ring** (2026-11-14, bitstream VU7, board).
  - New counters: VU1_RUN (0x0E8, GS clocks with a program in work) and VU1_STARVE (0x0EC). VU1_STARVE counts the GS clocks with a CODE, DATA or PASS command that waits for the ring. `sbp/cnt.py` reads 8 VU1 counters (25 columns).
  - Counter sums of VU7 (whole run, for each of 2399 frames): VU1_ACT 10.92 M, VU1_RUN 9.51 M (87 %). Also VU1_STARVE 0.21 M (1.9 %), VU1_XSTALL 2.38 M (in VU1_RUN) and GS busy 10.23 M.
  - VU1_RUN − VU1_XSTALL = 7.14 M GS clocks = 5.35 M VU clocks for 3.49 M pairs. This gives 1.54 VU clocks for each pair (Sim with ACC2: 1.59 to the ends of the programs).
  - Thus the feed of the ring is not the limit. The work of VU1 is the program time. Fewer VU clocks for each pair or a faster VU clock decrease it.
- **K169 An adder of 2 clocks in `vu_fmac` gives a frame of 74.32 ms** (2026-11-14, sim, OOC, bitstream VU7, board, PLAN_PERFORMANCE D.4). The ACC distance is 2.
  - Data path of LEAN: A1 orders the operands by their absolute value. The close path (a subtraction with an exponent difference of 0 or 1) makes the exact difference and its leading zeros in A1.
    The far path (all other cases) makes the alignment in A1. In A2 its sum has the first 1 at bit 27, 26 or 25 (a shift of 1 bit or less). A2 then rounds and fixes both paths.
  - Thus the old normalise shift (A2: count of the leading zeros, A3: shift) is only in the close path, and it has no alignment shift. LAT 7 to 6, `VU_LEAN_ACC_D` 3 to 2.
  - Sim, 699 fight programs (LEAN, `RDY_PCT=100`): 2151108 to 1828029 clocks. To the ends of the programs: 2024194 to 1700551 (1.891 to 1.589 clocks for each pair). The single known difference (program 392, K149).
    Stall letters for each pair: u 0.634 to 0.342, h 0.155 to 0.140. Also o 0.067 to 0.073, b 0.031.
  - `vu_fmac_tb` LEAN with 2000000 vectors of `vu_fmac_vectors` (seed 7): 0 errors. `vu_upper_tb` LEAN (host vectors, also `GAP_PCT=0`): PASS. `vu1_port_tb`: PASS.
  - OOC of `vu1_core` at 150 MHz: fmax 152.2 MHz, 30412 LUTs. The worst path: ACC bypass, close difference, count of the leading zeros (23 logic levels).
  - Bitstream VU7 (VU6 values, K168 counters, ACC2): WNS −0.198 ns (GS clock), +0.021 ns (VU clock). 161818 CLB LUTs.
  - Fight (`sbp/run1.sh vu7 vu/ps2run-e2 PS2_VU0_MACRO_FLAGS=0 PS2_VIF_THREAD=1 PS2_VU1_FPGA=1`, program deleted 2026-11-15): 80.02 ms to 74.32 ms for each frame. 8 of 8 pictures equal, EE cycles equal (55545375724).
    Ring writes 43.3 ms, drain 23.9 ms for each vsync.
  - Without `PS2_VU1_FPGA=1` the vector units thread runs VU1 on the CPU (82.96 ms, vector units 82.92 ms). Give the three values for each VU1 run.
- **K170 The last stage of `vu_fmac` LEAN gives a register distance of 5** (2026-11-14, sim, OOC, bitstream VU8, board, PLAN_PERFORMANCE D.8). The change puts the last stage in the adder stage. It also gives a frame of 72.60 ms.
  - The stage A2 also selects MAX, MINI and ABS, merges the lanes with dest and makes the MAC flags. LAT 6 to 5. The ACC bypass of `vu_fmac` is not necessary: `i_acc` gets the write-back of `vu_upper` in the same clock.
  - Sim, 699 fight programs: 1828029 to 1717529 clocks. To the ends of the programs: 1700551 to 1589536 (1.589 to 1.485 clocks for each pair). The single known difference (program 392).
    Stall letters for each pair: u 0.342 to 0.291 (ACC 0.242, register 0.049), h 0.140 to 0.100. `vu_fmac_tb` LEAN 1000000 vectors: 0 errors. `vu_upper_tb` LEAN: PASS.
  - OOC of `vu1_core` at 150 MHz: WNS +0.133 ns, 31287 LUTs. The worst path is in the issue logic again.
  - Bitstream VU8 (VU7 with LAT 5): WNS −0.227 ns (GS clock), 0.000 ns (VU clock). Fight: 74.32 ms to 72.60 ms for each frame, 8 of 8 pictures equal, EE cycles equal.
  - Counter sums (whole run): VU1_RUN 9.51 M to 9.35 M, VU1_XSTALL 2.38 M to 2.57 M. RUN − XSTALL 7.14 M to 6.78 M. The GS stops VU1 more often: the GS is the next limit.
  - Remaining stalls of the fight programs: ACC chains 0.242 clocks for each pair (ACC distance 1 needs an adder of 1 clock). Lower hazards 0.100 (DIV after a branch 0.046: the divide unit needs 9 clocks).
- **K171 An overflow ring of the PATH1 FIFO in DDR gives a frame of 60.97 ms** (2026-11-14, sim, bitstream VU9, board). The GS is now the limit.
  - Reason: VU1 and the GS were in work at different times. With VU8, VU1 waited for the GS in 2.57 M clocks (VU1_XSTALL) of each frame. The GS waited for VU1 in 3.05 M clocks (VU1_ACT − VU1_BOTH) of each frame.
    The block RAM was full (K167) and all 96 URAM are in use. A test without the vsync drain (`PS2_GS_FPGA_NODRAIN=1`, program nd) gave only 72.60 to 71.77 ms.
  - `vu_p1ddr` (build value `GS_VU_P1DDR=1`) is behind the PATH1 FIFO of `vu1_port`, in the GS clock. When the FIFO is half full (`o_rhalf` of `vu_xfifo`), the unit goes into the spill mode.
    The quadwords go into two buffers of 15. A full buffer goes to DDR as one burst of 16 beats (a header beat with the number and the path bits, then the data).
    The ring has 2 ** 16 blocks of 256 bytes (16 MiB at 0x71000000, the part of the reserved region after the frame buffers). The read side reads a block only after its write response.
  - Partial block: with `i_hi` = 1 a buffer goes to DDR when the read side has no work. Drain: with `i_hi` = 0 and an empty DDR side, the unit gives the buffer from its head and goes back to the direct mode.
    The first version had no drain: with a slow constant input the unit never went back to the direct mode (testbench).
  - Block design: master `m_p1_axi` on the port S03 of `gs_axi` (HP2). The interface must be in `ASSOCIATED_BUSIF` of `aclk` (else `validate_bd_design` stops: FREQ_HZ 100000000 against 199980000).
  - `vu_p1ddr_tb`: an AXI slave model with random ready values and delays, rings of 2 to 65536 blocks, 200000 quadwords. The order is correct in 7 configurations. The negative control fails as required.
  - Bitstream VU9 (VU8 with `GS_VU_P1DDR=1`): WNS −0.166 ns (GS clock), +0.003 ns (VU clock), 166738 CLB LUTs, block RAM 270 tiles.
  - Fight: 72.60 ms to 60.97 ms for each frame (−16.0 %). 8 of 8 pictures equal, EE cycles equal. Ring writes 30.1 ms, drain 23.8 ms for each vsync.
  - Counter sums (whole run): clocks 15.13 M to 12.07 M, GS busy 10.40 M to 10.11 M (84 % of the clocks). VU1_XSTALL 2.57 M to 0, VU1_ACT 10.80 M to 7.70 M. VU1_SPILL 9.25 M (77 % of the clocks in the spill mode). The VU1_SPILL error bit is 0.
  - Thus the GS is the limit now: textured sprites 4.31 M clocks (3.62 M without and 0.69 M with the overlap mode). Textured triangles 3.74 M, triangles without texture 0.92 M.
- **K172 A prefetch of the next line in the texture cache gives a frame of 60.20 ms** (2026-11-14, sim, bitstream VU10, board). The cache is the texture cache of the pixel path.
  - Reason: the 128 channel shuffle sprites of each fight frame (PSMCT16, 8 pixels wide, nearest filter, K161) go through the pixel path. The tile path does not take a 16-bit frame.
    The pixel path takes one pixel in each clock, but each line fill of `gs_texc` (16 words) stopped S1 for about 13 clocks. A line has 16 pixels of the strip. Window 48.25 % to 48.35 %: 14336 fills, 187630 wait clocks of 808800.
  - `gs_texc` (generic `PREF`, build value `GS_TEX_PREF=1`): for nearest quads a fill of the next line (line address + 1). Trigger 1: a demand fill with the line address of the last demand fill + 1. Trigger 2: the first hit in a line that came by a prefetch.
  - S1 continues to hit while the prefetch fills. The victim is not a way of the quad in S1. In PSMCT16 the 4 lines of a block and the blocks 0 and 1 of a page column are in sequence. Thus 2 of 8 lines need a demand fill.
  - The testbench has the phase S (vertical walks with jumps and writes into the next lines). The fills of the prefetch must be 16 words of one line in order. A mutation (no invalid victim) fails as required.
  - Window 48.25 % to 48.35 %: 808800 to 705002 clocks (−12.8 %), demand fills 14336 to 3198, memory equal.
  - A prefetch of the next line in the texture lanes of the tile path (bilinear triangles) does not help. Window 45 %: lane wait 49306 to 48640 clocks, more fills. The triangles do not walk the texture in line order.
  - Bitstream VU10 (VU9 with `GS_TEX_PREF=1`): WNS −0.224 ns (GS clock).
  - Fight: 60.97 ms to 60.20 ms for each frame. 8 of 8 pictures equal, EE cycles equal. GS clocks 12.07 M to 10.84 M for each frame, GS busy 10.11 M to 9.64 M. Texture cache fills 0.124 M to 0.071 M, S1 wait 1.64 M to 1.02 M.
  - The frame time follows the GS clocks less now. The emulation thread needs 50.04 ms, and the GS is in work for 48 ms of each frame.
- **K173 The vsync must not wait for the GS** (2026-11-14, board, bitstream VU10, fork `42d7622`). A fence in the stream and a present thread give a frame of 53.21 ms.
  - Reason: at each vsync the emulation thread waited for GIF idle (drain, 23.0 ms of each frame with VU10). The drain is necessary only for the display frame: `gsfpga_disp_start` must see the GS memory after all earlier GIF data.
    With VU10 the GS needs 48 ms and the emulation thread 50 ms of each frame. The drain made the two sides serial for a part of the frame.
  - Test without the drain (program nd, `PS2_GS_FPGA_NODRAIN=1`): 53.26 ms for each frame. The pictures of `--frames-dir` come from the GS memory after a drain of `sync_memory`. Thus they do not show the display frame.
  - Fence: `gs_events` changes LBLID (register SIGLBLID) for a LABEL write only after `gs_core` has drawn all earlier data (idle for SETTLE clocks). The runtime does not use the SIGLBLID of the FPGA for the game. No HDL change is necessary.
  - `PS2_GS_FPGA_ASYNC=1` (fork `runtime/src/gs/fpga.cpp`): the vsync sends an A+D write of LABEL with the tag 0xA5 in the bits 31..24 and a fence number. It also gives the display frame to a present thread (a maximum of 3 jobs).
    The present thread reads SIGLBLID until the fence number comes (timeout 500 ms), then it does the steps after the drain. If newer fences are also done, it shows only the newest frame. A GS reset and a saved state wait until the thread has no job.
    The fence uses the path value 0 in `route`: it waits for the end of an open tag of each path.
  - Fight: 60.20 ms to 53.21 ms for each frame (−11.6 %). 8 of 8 pictures equal, EE cycles equal. 2400 display frames, 0 skipped, 0 fence timeouts. The present thread waits 42 ms for each fence (the GS is about one frame behind the emulation).
  - HDMI (HDMI capture, `sbp/live.sh`): the live output with `PS2_GS_FPGA_ASYNC=1` shows complete pictures, the same as without the variable.
  - The emulation thread (50.4 ms CPU time for each frame) is now the limit.
- **K174 One FPCR switch for each group of VU0 macro instructions gives an emulation thread of 48.85 ms** (2026-11-14, board, fork `eee54a6`).
  - Reason: each add and each mul of a macro instruction (`vu.hpp`, `add4`, `mul4`) wrote the FPCR two times. The first write sets the mode of the console, the second write the old value. On the A53 the two MSR instructions take about 60 % of the time of a macro instruction.
  - `recomp/codegen.cpp` (`group_macro_ops`): a group is two or more macro instructions with only integer lines, register moves, `vu::move` and `ld128`/`st128` between them. A label, a branch or a call ends the group.
    The group starts with `vu::fpcr_on()` and ends with `vu::fpcr_off()`. It calls the forms without the switch (suffix `_rz`). `ld128_rz` and `st128_rz` set the old FPCR for the slow memory path, because a handler can use float operations.
  - GoW2: 2863 groups in the 118 units. The units are equal to `gow2-v6` apart from the groups (check of the scratch output).
  - Test: `tests/vu_macro_simd.cpp` part "groups" (2 to 6 random instructions with the `_rz` forms against the normal forms, FPCR after `fpcr_off`). PASS on AArch64 (qemu) and AVX2.
  - Fight (VU10, `PS2_GS_FPGA_ASYNC=1`), 8 of 8 pictures equal, EE cycles equal. Emulation thread 50.37 ms to 48.85 ms CPU time, frame 53.21 ms to 52.75 ms.
  - The frame time follows the emulation thread less now: the GS needs about 48 ms of each frame (K172).
- **K175 A texture cache of 64 sets in each lane gives a frame of 49.99 ms** (2026-11-14, Sim and board, bitstream VU11).
  - Build value `GS_TT_SET_BITS` (default 5): the number of sets of `gs_texc` in each lane of `gs_texlane` is 2^`GS_TT_SET_BITS`. Each set has 4 ways of 16 words.
  - Sim (`gs_core_tb`, fight frame 10500, `TT_LANES=2`): 10.62 M clocks (5 bits), 9.88 M clocks (6 bits, −7.1 %). Also 9.855 M clocks (7 bits). 4 lanes with 5 bits: 10.17 M clocks. The GS memory at the end is equal in all variants.
  - Thus a larger cache gives more than more lanes. 7 bits gives almost no more gain than 6 bits.
  - Route (VU11 = VU10 with `GS_TT_SET_BITS=6`): WNS −0.390 ns on the GS clock (4300 endpoints), LUT 74.46 %, BRAM 286 of 312 (91.67 %). The board runs correctly at this WNS, as with VU10 (−0.224 ns).
  - Fight (program e3): GS busy 9.64 M to 9.08 M clocks, lane fills 0.167 M to 0.094 M for each frame. Lane wait 1.82 M to 1.19 M, VU1_XSTALL 1.22 M to 0.68 M for each frame. Frame 52.75 ms to 49.99 ms.
    Emulation thread 48.97 ms, vector units 25.06 ms, render 27.17 ms CPU time. 8 of 8 pictures equal, EE cycles equal.
  - The emulation thread (48.97 ms) and the GS (9.08 M clocks = 45.4 ms) are both near the frame time now. A gain needs a change of both.
- **K176 gs_fbout does not write the border of a smaller picture: the runtime must make the border black** (2026-11-14, board, fork `3f403b3`, commit `-`).
  - Symptom: in the live output, the 512-pixel picture of the fight had wrong pixels at the left and right side. They were the last pixels of the 640-pixel picture before.
  - Reason: `gs_fbout` writes only the rectangle of the picture into the DRM buffer. The rest of the buffer keeps its old data.
  - Solution: `gs_drm_clear_border` (`gsfpga/gs_drm.c`) writes black outside the rectangle in both live buffers. It uses the placement of `gs_fbout` (centre, x offset a multiple of 4).
    `Fpga::present` calls it at each change of the picture size (`gs::picture_size`). The HDMI picture was correct after the change (user check).
  - Two CPU attempts gave no gain on the board. The first was SPU2 reverb without the 64-bit modulo (E6, 48.91 ms emulation). The second was one range check for `madd`/`msub` (48.84 ms). Both are reverted.
- **K177 With OVL_RECT, gs_core_tb must accept fewer primitives with the overlap rule than core_random** (2026-11-14, Sim).
  - Symptom: `make sim` had 24 FAILs in the spr loop since commit `-`, for example "textured primitives with the overlap rule: 48, expected 51". The memory and the picture were equal to the reference.
  - Reason: OVL_RECT (K161) removes the overlap rule of a sprite when the texture rectangle and the frame rectangle do not overlap. The model of `core_random` does not know this rule and counts these sprites.
  - Solution: with OVL_RECT, the testbench accepts a counter 4 that is equal to or less than OVL_PRIMS. Without OVL_RECT, the counter must be equal.
- **K178 A short dry decode of VIF1 and one ring message for each DMA** (2026-11-14, board, fork `407257d` and `3780feb`, bitstream VU11). They give 1.6 ms less on the emulation thread.
  - E4 (`407257d`): `vif::run_dry` decodes the commands 0x00 to 0x05, 0x14, 0x15 and UNPACK with mode 0 or 1 in a short loop. The other commands use `execute()`.
  - E5 (`3780feb`): `Ring::post_batch` adds the VIF1 words of a DMA to one open `kVif1` message. The DMA publishes the message at its end (`PublishVif1` in `dmac.cpp`). A message holds a maximum of 16 KiB.
  - Fight (CPU time for each frame, 8 of 8 pictures equal, EE cycles equal in all runs):

    | Program | Frame | Emulation thread | Vector units | Render |
    |---|---:|---:|---:|---:|
    | vr0 (before E4) | 49.96 ms | 48.91 ms | Not measured | Not measured |
    | d1 (E4) | 49.53 ms | 48.05 ms | 25.10 ms | Not measured |
    | b2 (E4 and E5) | 49.40 ms | 47.37 ms | 23.83 ms | 27.53 ms |

  - The GS was busy for 9.18 M of 9.58 M clocks (96 %) with b2. Thus the GS sets the frame time again.
  - A smaller VU ring (1 MiB) made the frame slower (57.79 ms). The size of K157 stays.
  - Fork `83a83ad`: without an HDMI sink there is no vblank and a flip does not complete. Each vsync then waited 1 s. Now, after one timeout, the vsync only looks for the event. A run with HDMI was correct (1590 frames). The path without HDMI was not tested.
- **K179 Programs without PIE give 1.24 ms less on the emulation thread** (2026-11-14, board, fork `3780feb`, bitstream VU11).
  - Clang of Ubuntu makes PIE programs by default. A PIE program loads the address of a global variable from the GOT before each access (`adrp`, `ldr` of the GOT entry, then the access). `st128`, `st32` and the generated code access many global variables.
  - The toolchain file `firmware/recomp/cmake/aarch64-linux-gnu.cmake` now gives `-fno-pie` to the compiler and `-no-pie` to the linker. All libraries of the fork are static.
  - Fight (program np, build tree `build/a64-np`), 8 of 8 pictures equal, EE cycles 55545375724 equal. Frame 49.40 ms to 49.15 ms, emulation thread 47.37 ms to 46.13 ms (for each frame). Vector units 23.57 ms, render 27.49 ms.
  - The frame (49.15 ms) is now 3 ms longer than the emulation thread. The GS sets the frame time.
  - A build tree that exists keeps its old flags in `CMakeCache.txt`. Make a new build tree to get the new flags.
  - Fork `2f4a65c`: `gs::queue::role()` is inline (one TLS access, no call). Program r1: emulation thread 46.13 ms to 45.84 ms, frame 49.16 ms. 8 of 8 pictures equal.
  - `pcsamp-sym.py` sets the base to 0 for a program without PIE, because the symbol addresses are absolute.
- **K180 The IOP interpreter with direct RAM access and pc in registers** (2026-11-14, board, fork `dfec6f0` and `a40269b`, bitstream VU11). It gives 1.42 ms less on the emulation thread.
  - Profile (fight, scratch histogram): the IOP interpreter runs about 83 k instructions in about 210 calls for each frame. 85.7 % of the instructions are in the sound driver 989NOMID. There is no wait loop to skip.
  - `dfec6f0`: loads and stores below 0x00800000 access the IOP RAM directly. A store uses the direct path only when no watch range is set (`g_watch_hi`). The interpreter checks for a thread switch only after a slow instruction (syscall, COP0, hardware access).
  - `a40269b`: `run<Probing>` keeps pc and npc in local values. It writes them to the CPU state before a syscall and reads them again after it.
  - Fight (CPU time for each frame, 8 of 8 pictures equal, EE cycles 55545375724 equal in all runs):

    | Program | Fork | Frame | Emulation thread |
    |---|---|---:|---:|
    | r1 | `2f4a65c` | 49.16 ms | 45.84 ms |
    | i1 | `dfec6f0` | 49.18 ms | 44.94 ms |
    | i2 | `a40269b` | 49.18 ms | 44.42 ms |

  - Attempts without a gain: a threaded dispatch with computed goto (44.65 ms) and larger IOP slices. Larger slices change the game (5 of 8 pictures differ), thus they are not permitted.
  - The frame stays at 49.2 ms, because the GS is busy for 9.21 M of 9.58 M clocks.
- **K181 Cold source data is the limit of the copy into the VU ring: no safe gain** (2026-11-14, board analysis, candidate C2).
  - The VU ring receives about 38 MB/s, which is about 1.9 MB for each frame. The copy reads source data that is not in the cache. The time of the copy is the time of these reads.
  - A copy with `stnp` (stores without cache allocation) made the emulation thread slower (44.80 ms against 44.42 ms).
  - A copy without the ring (the worker reads the EE memory) is not safe. The EE can change the data before the worker reads it.
- **K182 The tile path takes a frame in PSMCT16 and PSMCT16S, and the lane caches load the next line** (2026-11-14, Sim).
  - `TT_CT16` (generic of `gs_core`, build value `GS_TT_CT16`): a frame in PSMCT16 or PSMCT16S (PSM 0x02, 0x0A) also goes through `gs_ttile` and `gs_tile`. A tile then has the same 8 words, but only one half of each word. Bit 1 of the byte address selects the half, and `gs_pixel` writes only this half (byte enables). GoW2 uses such frames for the channel shuffle sprites (8 x 896 pixels).
  - `TT_PREF` (build value `GS_TT_PREF`): the cache of each texture lane loads the next line for nearest samples. It uses the generic `PREF` of `gs_texc`, as K172 for the pixel path.
  - Full frame sim (fight frame 10500, VU11 values): 9.875 M to 9.769 M clocks (−1.1 %). The memory is equal to the memory of VU11. Random sprites (`TT_CT16`, PSM 0x00, 0x01, 0x02, 0x0A, 1 and 2 lanes): 32 of 32 PASS.
- **K183 A look ahead of 16 quads in each texture lane gives 5 % fewer GS clocks** (2026-11-14, Sim).
  - `TT_LOOK` (build value `GS_TT_LOOK`): `gs_texlane` reads the quads in its FIFO up to `TT_LOOK` quads before the quad in the cache. For each quad, `gs_texc` checks if the line is "on the way". Such a line is in the cache, in the snoop, in the prefetch queue, in the fill now, or in the quads of stage S1. If not, the line goes into the prefetch queue. The old prefetch triggers are off with `TT_LOOK` > 0.
  - Sprite window (fight, 50.0 to 50.2 %): 1.311 M to 1.226 M clocks. Window 45 to 50 %: 2.147 M to 2.029 M clocks. Full frame: 9.769 M to 9.375 M clocks. The memory is equal in all runs. Random sprites: 32 of 32 PASS.
- **K184 A line buffer of 2 lines in each texture lane removes most of the lane wait** (2026-11-14, Sim).
  - `TT_SBUF` (build value `GS_TT_SBUF`) needs `TT_LOOK` > 0. With it, `gs_texlane` reads the lines of the look ahead into a buffer of 2 lines while the read port is free. These lines are the hints of `gs_texc`, the prefetch queue first. The next fill of the cache comes from the buffer when the line is in it. A write to the line (`i_wr`, `i_wr2`, also in the clock of the accept) or `i_inval` marks the entry as not valid.
  - Sprite window: 1.165 M clocks (−11.1 % against VU11). Window 45 to 50 %: 1.937 M clocks (−9.8 %), the lane wait for each triangle goes from 107 to 65 clocks. Full frame: 9.212 M clocks (−6.7 % against VU11, 9.875 M). The memory is equal in all runs. Random sprites: 32 of 32 PASS.
  - Model of the setup (`ttmodel.py`, window 45 to 50 %): a setup of 17 clocks in place of 41 clocks gives −6 % of the chain clocks. A setup of 0 clocks gives −8.8 %. The real gain is about 2 to 3 %. Thus the faster setup of `gs_tri_dda` has a small gain now.
- **K185 With VU1_EN, gs_top_core_tb must not wait for GIF idle while a packet is open** (2026-11-14, Sim).
  - Symptom: the test `gstopvu1` of `make sim` (commit `-`) did not stop. Phase 1 and the display compare were correct (0 pixels differ). Then the testbench waited without end.
  - Reason: the event tests E4 and E8 send an open packet (a tag with 20 loops and only one quadword). Then they wait for GIF idle before the reset. `vu1_port` sends each packet as a PASS command. It stays busy (`o_busy`) until all quadwords of the packet came. Thus GIF idle never comes. The header of `vu1_port` permits a GIF reset only at the end of a packet.
  - Solution: the testbench runs E4 and E8 only without VU1_EN. The test `gstop` without VU1 still runs them.
- **K186 PGO with a profile of the fight gives 2.64 ms less on the emulation thread** (2026-11-14, board, fork `e641932`, bitstream VU11).
  - Profile of program i2 before PGO (PMU samples, emulation thread): VU0 macro operations about 13 %, EE units about 25 %, IOP interpreter 7.2 %. Also memcpy of `Ring::put` and `post_batch` 6.3 %, VIF dry decode 4.0 %, SPU2 job 3.9 %. There is no single hot spot.
  - The clang of the PC has the profile runtime only for x86. `firmware/recomp/scripts/pgo-rt.sh` copies the resource directory of clang and adds `libclang_rt.profile-aarch64.a` from the arm64 package of Ubuntu Ports. The toolchain file has the values `RECOMP_PGO_GEN` and `RECOMP_PGO_USE`.
  - `std::_Exit` runs no exit handler. Fork `e641932` calls `__llvm_profile_write_file` before it (a weak reference, no effect in a usual build).
  - Training run (instrumented program): 82.68 ms for each frame, 8 of 8 pictures equal, EE cycles 55545375724 equal. Profile 4.6 MB.
  - Fight (CPU time for each frame, 8 of 8 pictures equal, EE cycles equal):

    | Program | Frame | Emulation thread | Vector units | Render |
    |---|---:|---:|---:|---:|
    | i2 (fork `a40269b`) | 49.18 ms | 44.42 ms | 23.74 ms (r1) | 27.93 ms (r1) |
    | po (i2 with PGO) | 49.15 ms | 41.78 ms | 21.90 ms | 26.36 ms |

  - The frame does not change, because the GS sets the frame time (VU11). The gain shows with VU12.
  - Transparent huge pages for all memory (`echo always > /sys/kernel/mm/transparent_hugepage/enabled`, only for the run, the default is `madvise`). Result: emulation thread 41.78 ms to 41.52 ms, 8 of 8 pictures equal. The gain is small (near the noise of the measurement). Thus `madvise` for the EE memory has a low priority.
- **K187 Tags in flip-flops with 15 read ports are not routable, one LUTRAM copy for each read port is** (2026-11-14, OOC synthesis and Sim).
  - Symptom: the first VU12 build (`TT_LOOK`, `TT_SBUF`) had WNS −3.4 ns. With the hint and take registers of `gs_texlane` (the values of the clock before), OOC `gs_ttile` came to WNS +0.031 ns. The next full build failed in route with congestion in `tcache/cache/tags_reg`.
  - Reason: the tag array of `gs_texc` was flip-flops with 15 read ports. The ports were 4 probe lines, 4 lanes of S1, the prefetch queue, 4 lines of the look ahead and 2 snoop registers. Each port made a large multiplexer.
  - Solution: one copy of the tags in distributed RAM (`ram_style` "distributed") for each read port and each way. All copies have the same write port (the victim write in `F_VICT`).
  - OOC `gs_ttile` (2 lanes, 5.0 ns): WNS +0.031 ns to +0.573 ns, LUT 43414 to 28857, registers 19957 to 14797. Sprite window and window 45 to 50 %: the clocks and the memory are equal to K184.
  - Bitstream VU12 (VU11 values and `GS_TT_CT16=1 GS_TT_PREF=1 GS_TT_LOOK=16 GS_TT_SBUF=1`): WNS −0.118 ns (150 endpoints, from `gs_tile` to `gs_pcache`), 164375 LUTs. A measurement bitstream as VU11 (WNS −0.390 ns).
  - Board, fight, program po (K186): 49.15 ms to 46.88 ms for each frame. 8 of 8 pictures equal, EE cycles equal. The GS is busy for 97.3 % of the clocks (VU11: 99.8 %), thus the GS still sets the frame time.
- **K188 gs_xfer writes 4 pixels in each clock for aligned PSMT4 transfers** (2026-11-14, Sim).
  - The fight frame has 18 IMAGE transfers: 12 in PSMCT32 (120064 pixels) and 6 in PSMT4 (495616 pixels, 80 %). All have DSAX 0, DSAY 0 and RRW a multiple of 32. `gs_core` writes no primitive during a transfer, thus each pixel cost one clock of the frame.
  - In the PSMT4 layout (`inner4` of `gs_addr`), the byte in the word is x4 x3 and the nibble is y1. Thus the pixels x + k + 8 j (j = 0 to 3) of one row are in the same word. If DSAX and RRW are multiples of 32, a quadword is the row part x = 32 n to 32 n + 31.
  - `GROUP4` (generic of `gs_xfer`, `XF_GROUP` of `gs_core`, build value `GS_XF_GROUP`): for such a transfer, `gs_xfer` writes 8 words for each quadword. Each word has the 4 nibble enables of its pixels (mask 0x55 or 0xAA). The other transfers stay at one pixel in each clock. `gs_pcache` does a read-modify-write for each write, thus the 4 nibbles cost one write.
  - A half word of HWREG (64 bits) is a half group: 8 words with 2 nibble enables. The CPU GS writes the pixels of each data word at once. Thus the unit must not wait for a full quadword (the first version without half groups had 97 errors in the unit test). With `GROUP4`, the data buffer has 192 bits in place of 160 bits. Else the unit stops with 64 bits in the buffer.
  - Unit test (`gs_xfer_tb`, 3149 groups, 12 % of the transfers aligned PSMT4): GROUP4 false and true, GAP 0 and 20, 0 errors. With GROUP4: 2236184 to 1811207 clocks.
  - Bitstream VU13 (VU12 values and `GS_XF_GROUP=1`): WNS −0.419 ns (1107 endpoints, worst path in `gs_tile`), 164679 LUTs. Board, fight, program po: 46.88 ms to 46.29 ms for each frame. GS busy 97.3 % to 96.0 % of the clocks (about −0.23 M clocks for each frame). 8 of 8 pictures equal, EE cycles equal. The mean frame of the fight has fewer IMAGE transfers than frame 10500.
  - Stimulus with all 18 transfers of the frame (window 99.9 to 100 %). The kicks before the window are removed. Clocks: 1.460 M to 0.963 M. The difference is −497 k clocks, 5.4 % of the full frame of 9.212 M clocks. Writes: 615680 to 243968. The memory is equal.
- **K189 The setup of gs_tri_dda needs 32 clocks in place of 41 clocks** (2026-11-14, Sim, OOC synthesis).
  - The setup is a chain: area, reciprocal R of the area, the products of NX and NY with R (DX, DY), then O. The products of NX and NY come at the same time as R. Thus the area and the divider set the time.
  - Area: two own multipliers (18 x 18 bits) give the products 1 clock after the differences. The area is ready at the end of `S_PREP2`. Before, the area used the multipliers of the attributes (state `S_AREA`, 5 clocks more).
  - Divider: 9 steps of 3 bits (multiples 1 to 7 of the normalized area) in place of 13 steps of 2 bits. Both give floor(2^59 / am). A Python model checked 200000 random values of am.
  - OOC `gs_tri_dda` (`PIPE=true`, 5.0 ns): WNS +1.063 ns. The worst path is not in the divider.
  - Window 45 to 50 % of the fight frame (probe T): setup 40.9 to 32.0 clocks. Window clocks 1.937 M to 1.908 M (−1.5 %). The memory is equal. The cycle model (`ttmodel.py`) gave −2.7 % of the chain clocks for a setup of 32 clocks.
  - Full frame sim (fight frame 10500, VU12 values with `XF_GROUP` and the new setup): 9.212 M to 8.451 M clocks. This is −8.3 % for IMAGE and setup together. Clocks with the tile triangle path in work: 5.604 M to 5.346 M (−4.6 %). The memory is equal to the memory of VU12.
  - Bitstream VU14 (VU13 values and the new setup): WNS −0.230 ns (731 endpoints, worst path in `gs_pcache`), 164990 LUTs. Board, fight, program po: 46.29 ms to 45.82 ms for each frame, GS busy 96.0 % to 91.9 % of the clocks. 8 of 8 pictures equal, EE cycles equal. The emulation thread (41.98 ms) is now near the frame time.
- **K190 The IOP on a worker thread of its own gives no gain. The IOP time is interpreter work, not cold caches** (2026-11-14, board, VU14, program po).
  - PMU profile of the fight (`sbp/psamp2.sh`, 50 s): the emulation thread has `iop::run` 8.9 %, the SPU2 job 4.6 % and `vif::transfer_words` 5.9 %. The memcpy of `Ring::put` and `post_batch` has 7.6 %. The VU0 macro operations and the generated units are the rest.
  - Test program pq (not in the fork): with `PS2_IOP_CORE=1`, `sync_iop` gives each IOP run to a worker thread and waits in a spin loop. The order of the operations stays the same.
  - Result: frame 45.79 ms (po: 45.34 ms and 45.82 ms), 8 of 8 pictures equal, EE cycles equal. `PS2_IOP_LOAD=1`, frames 11100 to 11200: `sync_iop` 5.43 ms with the worker, 5.62 ms without it. The interpreter needs 3.30 ms for 97 k IOP cycles (34 ns for each cycle). The SPU2 needs 1.65 ms for 25 ticks.
  - Thus the hypothesis of K164 (cold caches) is not correct. A gain needs a faster IOP interpreter or a faster SPU2 tick. Another way is an IOP that runs in parallel with the EE (E9, lockstep of SIF and events).
  - `sbp/psamp.sh` waits 120 s before it samples. The fight now ends before this time (45 ms for each frame). `sbp/psamp2.sh` finds the process with `pgrep -n -f` and takes the delay from the command line (40 s).
- **K191 A SPU2 tick in two passes gives no gain. The tick waits for its data** (2026-11-14, board, VU14, test program ps, not in the fork).
  - PC histogram of the SPU2 job (PMU samples of K190): 70 % in the sample loop of `render_voice`. Interpolation about 25 %, envelope about 20 %, the add to the dry and wet sums about 40 %. The fight has 23.7 active voices for each batch, 21.3 of them in the sustain phase.
  - Test: the envelope of a sustain voice only counts when its level cannot change in the batch. A first pass makes the samples, a second pass adds them without branches.
  - Result: the WAV of the fight is bit-identical (md5 `06243504…`, 40 s), 8 of 8 pictures equal, EE cycles equal. Sound chip 1.74 ms to 1.71 ms for each frame (frames 11100 to 11200). No gain, thus reverted.
  - Thus the time of the tick comes from cache misses (voice state, SPU2 RAM), not from the instructions. As for the IOP (K190), only a parallel thread can remove this time from the emulation thread.
- **K192 The render of the SPU2 tick on a worker thread removes 1.2 ms from the emulation thread. The frame stays at 45.78 ms: the FPGA side sets it** (2026-11-14, board, VU14, fork `7504987`).
  - A fully parallel IOP is not exact without a rollback. `kernel::run` gives the interrupts only at the slice boundaries (two calls are not equal to one call). Also, IOP jobs (SIF replies) write into the EE memory. Thus E9 starts with the SPU2 (E9a).
  - `PS2_SPU2_THREAD=1`: the render of a tick runs on a worker thread when no SPU2 interrupt can occur. This is true when bit 6 of ATTR is 0, or when the interrupt is already raised. The emulation thread joins before each access to the SPU2 (read, write, DMA, state, RAM, dumps, the next tick). The input frames of the tick, `feed_input` and the next tick stay at the tick time. The deferred RAM writes of `feed_input` come after the render, as in the serial order.
  - Board, fight, program pt (po with the change): WAV bit-identical (md5 `06243504…`), 8 of 8 pictures equal, EE cycles equal. Sound chip on the emulation thread 1.87 ms to 0.41 ms, `sync_iop` 5.70 ms to 4.52 ms (for each frame). Emulation thread 42.22 ms to 41.00 ms CPU time for each frame.
  - The frame time stays the same (45.78 ms). The frame went from 46.29 ms to 45.82 ms with VU14 (only GS changes). Thus the GS and the VU1 path in the FPGA set the frame time now, not the emulation thread. GS steps (G8) are on the critical path again.
- **K193 A look ahead of 16 quads and a write update make the full frame 5.2 % shorter** (2026-11-14, Sim and board, VU15). The look ahead is in the texture cache of the pixel path, and the write update can wait one clock. Board: frame 45.78 ms to 45.23 ms.
  - Cause (G8): the bilinear copies of the frame on itself (16 PSMCT24 sprites) wait for each texture fill. 65 % of the fills replace a line. All invalidations came from write updates that met a fill response at the block RAM write port.
  - `gs_core` generic `TEX_LOOK` (`GS_TEX_LOOK`): the texture cache of the pixel path (`gs_texc`) gets the line addresses of the next quads in its queue (depth 32). The lanes of `gs_texlane` do the same (K182). With `TEX_LOOK > 0` the generic `PUPD` of `gs_texc` is also true.
  - `PUPD`: a write update that meets a fill response waits one clock in a register. The line stays valid but does not hit. The update writes in the next clock without a fill response. Its line must still be valid and must not be the line of the fill in progress. A second update that cannot wait makes its line invalid.
  - Window sim (99.362 % to 99.375 % of frame 10500): 1337671 clocks, `TEX_LOOK=8` 1204008, `TEX_LOOK=16` 1190958. `TEX_LOOK=16` and `PUPD`: 1159834 (−13.3 %), overlap clocks 451925 to 274099, 0 invalidations. The memory is equal.
  - Full frame sim (frame 10500, VU14 values): 8451392 to 8008341 clocks (−5.2 %). The memory is equal (md5 `7d0cd402…`). A texture cache with 128 sets (`SET_BITS=7`) gives only 8409772 clocks (−0.5 %), thus it is not used.
  - Unit test of `gs_texc`: 4 new configurations with `PUPD` PASS. The test does not find a negative control (no hit block and no stall for the waiting line). The test makes only 31 to 56 waiting updates. The full frame sims are the stronger check here.
  - Bitstream VU15 (VU14 values and `GS_TEX_LOOK=16`): WNS −0.605 ns (4031 endpoints, worst path `res_rd` to `res_count` in `gs_core`, 21 logic levels), 165570 LUTs. Board, fight, program pt with `PS2_SPU2_THREAD=1`: 45.78 ms to 45.23 ms for each frame. GS busy 7.81 M to 7.55 M clocks for each frame (mean of the run). Overlap clocks 0.71 M to 0.46 M. 8 of 8 pictures equal, EE cycles equal. Emulation thread 40.53 ms.
- **K194 After VU15 the VU1 in the FPGA sets the frame time. DATA commands that write while a program runs give a frame of 42.67 ms** (2026-11-15, Sim and board, VU16, fork `0e91107`).
  - Counters of VU15 in the fight (5 s steps): VU1_ACT 97 % to 99.9 % of the GS clocks. VU1_RUN 86 % to 89 %, GS busy 73 % to 87 %. The rings of the runtime are never full (`PS2_QUEUE_STATS=1`: 0 producer stalls).
  - Cause: `vu1_port` did the commands one after the other. The runtime sends about 425 k quadwords of DATA and CODE for each frame (1.02 G quadwords in 2400 frames). At one quadword in each VU clock, VU1 did not run a program for about 2.8 ms of each frame.
  - On the PS2, VIF1 UNPACK writes the VU1 memory while a program runs. Only MSCAL, MPG and FLUSH wait for the end of the program. Thus the games use double buffers (TOPS).
  - `vu1_port` generic `DOVL` (`GS_VU_DOVL`): the program is in work from the start to `o_ended` (`r_busy`), and the executor goes on. A DATA command with sync = 0 starts while the program runs. CODE, RUN, PASS and DATA with sync = 1 wait. A RUN waits until the host buffer is empty.
  - `vu1_core` generic `HOVL`: a host buffer of 2 entries. It writes in a clock without LQ, SQ, ILW or ISW (`o_mem` of `vu_lower`). It writes only if no XGKICK packet can still read the qword (second check port `o_prot2` of `vu_xgkick`).
  - Fork `0e91107`: after FLUSH, FLUSHE or FLUSHA of VIF1 (until the next RUN) a DATA command has the sync bit (bit 121 of the tag). In the fight 714717 of 26719001 DATA commands (2.7 %) have it.
  - `vu1_port_tb`: 3 new configurations with `DOVL` and two long programs (300 NOP pairs). PASS. Negative controls: without the sync check 127 errors, without `o_prot2` 10 errors.
  - The test bench showed the limit of the rule. A DATA command with sync = 0 into a packet that the program sends later has no defined order (as on the PS2).
  - Bitstream VU16 (VU15 values and `GS_VU_DOVL=1`): WNS −0.459 ns (GS clock), −0.368 ns (VU clock), 165654 LUTs. Board, fight, program pu (pt with the sync bit) and `PS2_SPU2_THREAD=1`: 45.20 ms to 42.67 ms for each frame. 8 of 8 pictures equal, EE cycles equal, the same number of VU1 pairs.
  - Counters of VU16 in the fight: VU1_RUN 83 % to 97 %, GS busy 80 % to 99 %. Emulation thread 41.03 ms. Thus VU1 programs, the GS and the emulation thread are all near the frame time now.
- **K195 VU0 macro instructions that a PGO build can inline give 1.17 ms less on the emulation thread** (2026-11-15, board, VU16, fork `b53d21e`).
  - Profile of the emulation thread with VU16 (`sbp/psamp2.sh`, 41.45 ms CPU time): IOP interpreter 9.2 %. VU0 macro instructions (MADDAbc, ADDbc, MADDbc, SUB and others) about 12 %. Copies into the GS ring (`Ring::put`, `post_batch`) 6.6 %, `vif::transfer` 3.2 %.
  - The macro instructions were `noinline` (one copy for about 16000 calls). Thus each call loaded and stored the registers through indexes.
  - Fork `b53d21e`: with `PS2_VU_MACRO_INLINE=1` they are only `inline`. The PGO flags of `firmware/recomp/cmake/aarch64-linux-gnu.cmake` set it. clang inlines the hot calls of the profile. `ps2run` grows from 23.0 MB to 26.8 MB.
  - Board, fight, VU16, program pv (pu with the change, the same profile), 8 of 8 pictures equal, EE cycles equal. Emulation thread 41.03 ms to 39.86 ms, frame 42.67 ms to 42.39 ms.
  - The frame changed less than the emulation thread: the FPGA side (VU1 programs and GS) is near the frame time again.
  - A new profile with the fork `b53d21e` gives no gain. Training run: 80.17 ms for each frame, 8 of 8 pictures equal, EE cycles equal. Program p2: 39.92 ms (emulation thread), 42.37 ms (frame). Thus the old profile stays. Make a new profile only after a large change of the generated code.
- **K196 Textured sprites take 25 % of the GS clocks. A part of them did not use the tile path, because gs_tile checked the SCISSOR area** (2026-11-15, board counters, Sim).
  - Board counters of VU16 in the fight (5 s steps). Textured sprites without the overlap rule take 23 % to 26 % of the GS clocks in the two phases of the fight. VU1_ACT is 100 % in the late phase, GS busy 99.9 % in the early phase.
  - Sprites of fight frame 10500 (scratch probe P, one line for each textured sprite): 2.53 M clocks for about 2.3 M pixels. The channel shuffle sprites (8 x 896, PSMCT16, nearest) need 1.19 M clocks, the bilinear passes about 0.94 M clocks.
  - Cause: in the tile mode `gs_core` gave `gs_tile` the SCISSOR area for its checks. A chain of triangles needs this area. A frame of FBW 1 (64 pixels) with a SCISSOR of 512 pixels fails check 1 (x1 / 64 >= FBW). Thus 32 channel shuffle sprites of each frame used the pixel path. They needed about 9.9 k clocks for each sprite, 1.4 clocks for each pixel.
  - `TT_SBOX` (generic of `gs_core`, build value `GS_TT_SBOX`): a SPRITE does not chain. Thus its area is the sprite rectangle, clipped to SCISSOR. The rectangle goes from the floor of the minimum to the ceil of the maximum, aligned to the tiles of 4 x 2 pixels.
  - Window 50.05 to 50.075 % (16 channel shuffle sprites): 446206 to 426053 clocks, the memory is equal. Full frame: 8008341 to 7967244 clocks (−0.5 %), memory md5 `7d0cd402…` equal.
  - Another option is an area with the exact pixel box of `gs_tri_dda` (ceil16, ceil16m1). It also lets the sprites with an edge at a multiple of 64 pixels into the tile path. The window then has all 16 sprites in the tile path (420050 clocks), and the full frame needs 7935299 clocks. But the full frame memory has 34 words with a difference of 1. Thus the larger area stays. The cause is open.
  - Windows against the CPU GS with the exact box: 48 % to 59 %, 59 % to 70 %, 48 % to 70 % and 70 % to the end are equal. 59 % to the end has 344 words with a difference of 1 (the larger box: equal). In this window both boxes send the same sprites into the tile path. Thus the exact box removes pixels of a sprite in the tile path. The words are in the frames at FBP 8 and FBP 0 (bilinear PSMCT24 passes). Not continued: the gain is 0.4 % of the GS clocks.
  - The memory of the CPU GS for a stimulus: a scratch copy of `ps2gsreplay` with a memory dump at the end (`MEMOUT`), `PS2_GS_SPR_FIXED=1 PS2_GS_TRI_FIXED=1 PS2_GS_LIN_FIXED=8`. Fight frame 10500 gives md5 `7d0cd402…`, the memory of the simulation. A stop at a record (`STOPQW`) gives the memory for `MEMIN` of a window and the reference at its end.
  - Board VU17 (VU16 with `GS_TT_SBOX=1`, program px = pv), 8 of 8 pictures equal, EE cycles equal. Frame 42.25 ms against 42.39 ms, emulation 39.96 ms. WNS −0.263 ns (GS clock), +0.231 ns (VU clock), 165580 LUTs.
  - Line port: a model of the testbench has a line latency of 1 clock and no misses. It gives only −0.3 % (triangle window 45 to 47 %) and −8.4 % (sprite window). The channel shuffle sprites wait for the fills (one line of 16 words for each 16 pixels). But a faster line port is not a large gain for the frame.
- **K197 After VU17 the emulation thread, VU1 and the GS are all near the frame time. Three more candidates give less than 1.5 %** (2026-11-15, Sim and board, VU17).
  - Board counters of VU17 (`sbp/q17.cnt`, 5 s steps). In the early phase of the fight the GS is busy in 97 % to 99.9 % of the clocks. In the late phase VU1_RUN is 94 % to 97 % of the GS clocks, VU1_XSTALL is 0 and the GS is busy in 80 % to 90 %. Thus the GS sets the early phase and VU1 sets the late phase.
  - Profile of the emulation thread (`sbp/psamp2.sh p17 vu/ps2run-px 50 40`, 41.04 ms CPU time): IOP interpreter 9.7 %. Copies into the rings (`Ring::put`, `post_batch`, `vif::transfer`) 8.7 %, `spu2::write` 1.2 %. The program for `psamp2.sh` must have "ps2run" in its name (`pgrep`).
  - IOP interpreter: the samples are spread over the dispatch (two jump tables for each instruction). There is no single hot spot. Only a recompiler of the IOP code can give a large gain.
  - `spu2::write`: each access to the SPU2 waits (`join`) for the render of the tick on the worker (`PS2_SPU2_THREAD=1`). The wait is about 1 % of the thread. A write that waits in a list changes the time of the events that the write schedules. Thus it is not done.
  - Textured sprites in the tile path (full frame, probe P): the channel shuffle sprites need 0.82 to 0.93 clocks for each pixel. The 31 bilinear copies of the frame on itself with the overlap mode need 0.45 M clocks (about 2.1 clocks for each pixel).
  - A rule "the texels are after the pixel" for these copies is not possible: they read (x − 1, y − 1) to (x, y), the pixels before (diagonal order, recursive filter).
  - 4 texture lanes (`TT_LANES=4`) in the window 45 to 50 %: 1821372 to 1799052 clocks (−1.2 %), memory equal. The lane wait goes up (400678 to 617598). The lanes are not the limit. Not used.
- **K198 The generated code runs the passes of a delay loop at once. The emulation thread needs 38.88 ms (−1.08 ms), the frame stays at 42.24 ms** (2026-11-15, board, fork `51c2d84`).
  - Measurement M1 (`PLAN_PERFORMANCE.md` 11.7): the 118 units compiled again with `-g1` and the flags of `build/a64-pw` give the same code size as `ps2run`. Thus the line tables of these objects map the samples of `p17.samp` (deleted 2026-11-15) to the PS2 labels.
  - The profile of the generated code is flat. The hottest PS2 block is 0x00186D6C with 4.1 % of the thread. All other blocks have less than 1 %, and most of them are VU0 macro calculations.
  - 0x00186D38 waits for the vsync counter at 0x002D8108. The interrupt handler at 0x0018A3C8 increments it. The wait is a delay loop of 2000 passes ("addiu v0, v0, −1", 4 nops, "bnez"), then a new read of the counter.
  - The vsync comes after EE cycles (`system.cpp`, `schedule(kEventVblank, now() + frame_cycles())`). Thus the loop uses host time for EE time that the game waits.
  - Fix (`recomp/codegen.cpp`, `delay_loop`): in front of the branch of such a loop, the code runs m passes in one step. Here m = min(r − 1, budget / k), and k is the budget of one pass. One pass stays for the normal branch. Thus the counter, the budget and the preemption point are the same as with single passes.
  - GoW2 has 5 such loops (units 0021, 0022, 0057). Test `tests/codegen_delay_loop.py` (one loop with the line, one loop with an extra instruction without it). PASS.
  - Board (`sbp/gamel.sh dl1 vu/ps2run-dl`, VU17): EE cycles equal (55545375724), 8 of 8 pictures equal to `q17`. Emulation thread 39.96 ms to 38.88 ms CPU time. Frame 42.25 ms to 42.24 ms.
  - The frame did not change. Thus the FPGA (GS in the early phase, VU1 in the late phase, K197) sets the frame now, not the emulation thread.
- **K199 Measurements M1 to M4 of the plan "half the frame time": only VU1 and the GS can work in parallel. The EE code of the fight has one thread** (2026-11-15, board, host and Sim).
  - M1, threads of the game (x86 host, `--trace-threads`, frames 10500 to 10520): PS2 thread 1 runs all the time. Threads 2 and 3 wait for a semaphore. There is no thread switch. Thus two EE streams in parallel are not possible without a speculative split of one thread.
  - M1, wait loops: only the vsync wait of K198. The other hot blocks are calculations. H3 is complete with K198.
  - M2, loads and stores of the CPU state: 18.4 % of the samples in the hottest units are loads and stores of `ps2::Cpu` (lower limit). H2 can give about 5 to 8 ms (Estimate). The frame does not get this gain while the FPGA sets the frame (K198).
  - M3, VU1 with more cores (functional model `vudep.cpp`, schedule model `vusched.cpp`, 10000 programs from frame 10500 in sequence):
    - Two cores with a common data memory and no rule: 30 % of the programs give wrong packets.
    - The programs depend on the program before through the data memory: the triple buffer (offset 928) and header words (step 341). 48 programs (2.8 % of the time) also read registers of the program before.
    - A private data memory for each core with the order of the read-after-write words and of the XGKICK. With it, 2 cores give the factor 1.64 (K201 corrects the first value 1.57). With a common data memory: 1.03.
    - Each core then needs the addresses that a program reads from the program before. The hardware does not know them in advance. A table for each of the 542 programs (offline from the fork) or a speculative run with a check is necessary.
  - M4, GS of frame 10500 (full frame sim, probe T, VU17 generics, memory equal to the reference): 7.87 M clocks. 49080 tile triangles take 5.42 M clocks (69 %).

    | Pixels for each triangle | Triangles | Clocks for each triangle | Clocks of the class (union) |
    |---|---:|---:|---:|
    | 0 to 16 | 66 % | 26 to 54 (setup 32) | 1.24 M (16 %) |
    | 17 to 256 | 30 % | 94 to 209 | 1.30 M (16 %) |
    | More than 256 | 4 % | 574 to 5610 (0.8 to 1.0 pixels each clock) | 3.17 M (40 %) |

  - The large triangles have a lane wait in 32 % of their clocks (1.03 M of 3.27 M). Thus a second raster unit (G-P) also needs more memory bandwidth. The setup of 32 clocks is the limit of the small triangles.
- **K201 V1: two `vu1_core` units with speculation give the factor 1.73 for VU1. Two hardware threads in one core give only 1.41 and need changes in all units** (2026-11-15, model and OOC).
  - The rule of M3 (K199) was too strict: a qword that the next program writes before it reads it is not a dependence. The correct rule gives 2 cores 1.64 (start after the last dependent write, packets in program order) and 1.95 (packet buffer).
  - The last write of a dependent qword is not at a constant PC of the program. For the same code hash it is at 0108, 1340 or 08E0 (`release.py`). Thus a table of release PCs is not safe.
  - Speculation (`two.py`, 10000 programs): the younger core starts at once and starts again when the older core writes a qword that it read. Factor 1.65, 3375 rollbacks. The header qwords 315 and 656 cause most rollbacks: the older program writes them at about pair 104, the younger reads them at pair 4.
  - A predictor of 8 qwords (`two2.py`): a read of a qword that caused a rollback waits for the first write of the older program. Factor 1.73, 398 rollbacks. The copy of the stores of the younger core costs 56 qwords for each program on average.
  - Two hardware threads (`mt.py`, `mtspec.py`, clock trace of 400 programs from `vu1_core_tb`): 1.41. Speculation gives the same value with 1 rollback.
  - OOC `vu1_core` (EXACT false, LEAN, HOVL, 150 MHz): 28445 LUTs, 4 block RAM, 14 DSP, WNS +0.133 ns. Only `vu_fmac` (8.0 k) and `vu_efu` (6.0 k) can be shared between threads. `vu_flags` (5.2 k), the register files and the pipelines of `vu_upper` (6.4 k) and `vu_lower` (2.0 k) are necessary for each thread.
  - Decision: V1-2C (PLAN_PERFORMANCE section 12). K202: V1-2C does not fit in the device (BLOCKED by area).
- **K200 GS setup: a second `gs_tri_cov` (COV2) is bit-exact and gives −1.78 % GS clocks. The faster setup (SU_FAST, about 24 clocks) gives equal planes, but 9 words of the full frame differ** (2026-11-15, simulation and board).
  - COV2 (`gs_tri_dda` generic `COV2`, Tcl `GS_TT_COV2=1`): a queued start also starts the second coverage unit. Its records are ready at the `o_done` of the triangle before. Full frame `f1.stim`: memory md5 equal to the reference, 7825355 clocks.
  - SU_FAST (`GS_TT_SUFAST=1`): area in S_PREP2, first digit of the reciprocal in R_PRE, a second set of multipliers for DY and the second product of O. `gs_tri_dda_su_tb` (random triangles, `make sim`): the planes are equal to the setup of 32 clocks. Full frame: 7827618 clocks, 9 words differ (G and R bytes −1, tiles 0x73A, 0x65C0, 0x65C1, 0x65C3).
  - `gs_tri_dda_pipe_tb` has PIPE, queued starts, random `i_tr_ready` and `i_hold`, and 2000 to 3000 triangles. The records and the front planes with SU_FAST and COV2 are equal to the reference.
  - Cause (K208): an error of `gs_texc` (PUPD), not of the setup. SU_FAST changes only the timing. With the fix of K208 the memory of the full frame is equal with and without SU_FAST.
  - Bitstream VU18 (SU_FAST and COV2): WNS −0.904 ns, 9723 failing endpoints. The worst paths are in `tcache` of `gs_ttile` and `sb_res_out` of `gs_core`, not in the setup. It was never loaded on the board.
  - Bitstream VU19 (VU17 with `GS_TT_COV2=1`, `GS_TT_SUFAST=0`): WNS −0.307 ns (GS clock), −0.234 ns (VU clock), 172214 LUTs (VU17: 165580). Board, fight (`sbp/gamel.sh v19 vu/ps2run-dl PS2_VU0_MACRO_FLAGS=0 PS2_VIF_THREAD=1 PS2_VU1_FPGA=1 PS2_GS_FPGA_ASYNC=1 PS2_SPU2_THREAD=1`), 8 of 8 pictures equal to `q17`, EE cycles equal (55545375724). Frame 42.01 ms against 42.24 ms (VU17), emulation 39.12 ms, vector units 22.92 ms, render 23.44 ms.
  - Rule: give the run variables to `gamel.sh`. Without `PS2_VU1_FPGA=1` VU1 runs on the CPU and the frame is 80.07 ms.
- **K202 V1-2C in HDL (`vu1_dual`): the fight record of 400 programs runs in 444595 clocks against 688283 (factor 1.55). Each register lane needs its own rule** (2026-11-15, simulation).
  - The model of K201 did not log ILW and ISW. The game keeps state in single lanes of qwords 928, 929, 656 and 0x13B. Thus the memory conflicts must be lane-exact: the lane table keeps the read and write sets for each lane of `PRED` qwords.
  - Register dependence (serial run, 399 programs): all programs read VF5.z before they write it (`MUL.xyzw vf5, vf5, vf9` at pc 0x220). The older program writes that lane at 93 % of its run. A rule "wait for the lane" gives no gain.
  - Poison bits: an old lane gives a poison, the core follows it. A conflict comes only at a sink. This alone did not change the rollbacks (275).
  - Sign read: VF9 is zero there, thus the product is a zero, and only the sign of VF5 counts. The control compares the sign at the commit. Rollbacks 275 to 49, clocks 600958 to 444595.
  - Flags: the random chains of `vu1_vectors` (CHAIN argument) found a read of old flags after the commit. Fix: at the commit the younger core gets the flags of the older core for the parts that are not its own (`vu_flags` `i_fold_we`). After the fix: 20 chain runs of 600 programs PASS, also with output stops and a lane table of 2 entries.
  - Results (`vu1_dual_tb`, EXACT false, LEAN): serial 688283 clocks (78054 clocks of drain and copy), parallel 444595 clocks. Also 49 rollbacks, 19519 clocks of predictor wait, 83854 clocks of copy. `c_ferr` = 0.
  - V1.4 (commit `-`): `vu1_port` generic `DUAL` (needs `DOVL`). `vu1_port_tb` with and without `DUAL` PASS. `gs_top_core_tb` with draw-vu1 (one core, DOVL, DUAL): GS memory and picture equal to the reference.
  - OOC of `vu1_dual` (EXACT false, LEAN, 150 MHz, xczu7ev-2): 94.8 k LUTs, WNS −8.168 ns. Worst path: `first_reg(cp_todo)`, the read multiplexer of the older core and the write port of the younger core in one clock.
  - Fix 1: the register copy (P_RCOPY) and the sign test (P_SCHK) have two stages now (`cp_n`, `cp_m`, `sc_n`, `sc_m`). WNS −5.307 ns. Next worst path: `pair_c` of a core, the combinational `conf_y` and the next state of P_DRAIN and P_HOLD (40 logic levels).
  - Fix 2: P_DRAIN and P_HOLD read only the register `rb(y)`. P_SCHK also reads `rb(y)`, thus a conflict in the last clock of P_HOLD still gives a rollback. Fight record 445161 clocks, 49 rollbacks, 20 chain runs PASS.
  - Fix 3: the host write goes into the core at once. Its entry in the store queue (`sk_c`, `sk_l`) comes in the first clock without a store of that core. Thus the store decode of one core does not control the host write of the other core. OOC WNS −4.344 ns before fix 3 (path: store decode of core 1, host write, `rbit` of core 0, 45 levels).
  - Fight record 463503 clocks (61 rollbacks) against 445161 clocks (49 rollbacks). 20 chain runs and 4 `vu1_port_tb` configurations with `DUAL` PASS. OOC WNS after fix 3: −1.912 ns at 150 MHz. Thus `vu1_dual` needs more stages before a bitstream.
  - Area: in the routed VU19 one `vu1_core` has 27 k LUTs (`report_utilization -hierarchical`). In OOC, `vu1_dual` is 2.73 times a `vu1_core` without SPEC (34.7 k LUTs).
  - Bitstream VU20 (VU19 with `GS_VU_DUAL=1`): the synthesis of the GS IP alone gave 218903 LUTs (95.0 %, before `opt_design`). It also gave 294 of 312 BRAM tiles (VU19: the GS has 278 BRAM tiles, the full design 286). The implementation did not run: the IP output files were deleted because `vu1_dual.vhd` changed during the run. Result: BLOCKED. V1 with two full cores does not fit in the XCZU7EV with the current GS.
  - G-P does not fit either. A second `gs_ttile` (VU19: 27985 LUTs, 32 RAMB36 and 10 RAMB18) and `gs_tile` (8110 LUTs) give about +40 k LUTs and +37 BRAM tiles. Thus the design needs about 323 of 312 BRAM tiles.
- **K203 V2 (a reschedule of the VU1 programs) gives at most 1.4 % of the VU1 clocks. The ACC chains are the stalls, and a reschedule cannot remove them** (2026-11-15, simulation and cycle model).
  - Trace: `vu1_core_tb -gTRACE` with the 699 fight programs (EXACT false, LEAN, `RDY_PCT=100`): 1070155 pairs in 1717529 clocks. Clocks without an issue for each pair: u 0.291, h 0.100, o 0.061, b 0.031. Program 392 has the known difference (K149).
  - The PS2 programmers scheduled the hot code by hand. In the vertex loops all upper slots are full. The chains `ADDA`, `MADDA`, `MADDA`, `MADD` follow each other, and each link waits 1 clock (ACC distance 2). VU1 has one ACC register, thus two iterations cannot interleave their chains.
  - The other stalls: the clip loop at 0xCD8 to 0xD80 waits for the MAC flags (`FMAND`, 4 clocks) and the clip flags (`FCGET`). The lower hazards at 0x6A0 and 0x528 are DIV and WAITQ (about 50 clocks for each pass).
  - Bound (`firmware/recomp/tools/vu1model/v2bound.py`): a list schedule of whole pairs inside the 250 basic blocks that run. Model stalls (u, h, b) 0.445 to 0.434 clocks for each pair with the flag and memory rules. Without the flag rules: 0.425. That is 0.7 % to 1.4 % of 1.485 clocks for each pair.
  - Consequence: V2 is not worth the work. Only the hardware can remove the ACC stalls. With an ACC distance of 1, the cycle model gives 1.367 against 1.508 clocks for each pair (−9 %, `vu1model.py`, D_up 5).
- **K204 V4: the ACC adder of `vu_fmac` LEAN in one clock (ACC distance 1) gives a frame of 39.94 ms (VU19: 42.01 ms). The VU clock does not close timing** (2026-11-15, simulation, route and board).
  - Design: stage A2 reads ACC and adds in one clock (function `ladd`). Two adders work in parallel: one with `i_acc_rf`, a fixed shadow of ACC (`accf` in `vu_upper`), and one with `r_res` of the word before (`p_sel`). The select comes after the adders. A host write of ACC also writes `accf`. The ACC value that the host reads back does not change.
  - Simulation: `vu_fmac_tb` PASS (the testbench gives fixed ACC values, `acc_f`). A mutant that reads ACC in A1 gives 10 errors, thus the tests see a wrong ACC timing. Fight record of 699 programs: 1589536 to 1457274 clocks to the ends of the programs (−8.3 %), program 392 has the known difference (K149).
  - OOC of `vu1_core` at 150 MHz: WNS −0.235 ns. Bitstream VU21 (VU19 values and V4): WNS −1.597 ns (VU clock, path `a1(ma)` to `r_mac` and `r_res`, 34 levels, 11 CARRY8). WNS −0.433 ns (GS clock), 176282 LUTs (76.5 %), 286 BRAM tiles. Copy in `firmware/build/zcu106/vu21`.
  - Board, VU21, program `vu/ps2run-dl`, the run variables of K200: EE cycles equal (55545375724), 8 of 8 pictures equal to `sbp/f_q17`. Frame 39.94 ms, emulation 39.00 ms, vector units 22.82 ms, render 22.68 ms. PASS. Fence wait of the render thread 69.9 s (VU19: 64.7 s): the GS is now more often the limit.
  - Rule: the full design adds about 1.4 ns to the OOC path of the VU clock. VU21 is a measurement bitstream. A release needs a shorter ACC path (for example the select of `p_sel` before the alignment) or a VU clock of about 120 MHz.
- **K205 V4 timing: the select of ACC and a new `ladd` decrease the VU path** (2026-11-15, simulation, route and board). The select of ACC is in stage A1. The path goes from −1.597 ns to −0.623 ns. The frame time does not change.
  - Design: stage A1 selects the ACC operand of MADD and MSUB (`r_res` when `p_sel` is 1, else `i_acc_rf`). Stage A2 has no ACC mux. The `p_sel` adder with `r_res` stays.
  - New `ladd`: the order uses only the exponents. The sticky bits use a thermometer mask. A close path calculates the difference 0 and 1 without a shifter. The far path calculates the three round results in parallel and selects one. The result is bit-equal.
  - Simulation: equivalence test of the old and the new `ladd`, 50 million random operand pairs, 0 differences (a mutant gives 6609 differences). `vu_fmac_tb` PASS at gap 0 %, 20 % and 50 % (`acc_f` now comes from `acc_3`). Fight record: 1457274 clocks, only program 392 differs (K149).
  - OOC of `vu1_core` at 150 MHz: WNS −0.041 ns, the `vu_fmac` paths have positive slack, 37460 LUTs (+4.4 k).
  - Bitstream VU22 (VU21 with this change): WNS −0.623 ns (VU clock, path `r_res` to `r_res` through the `p_sel` adder, 26 levels). WNS −1.024 ns (GS clock, path `xf_rd` to `tf_rq`, other placement), 176421 LUTs (76.6 %). Copy in `firmware/build/zcu106/vu22`.
  - Board, VU22, program `vu/ps2run-dl`, the run variables of K200: EE cycles equal (55545375724), 8 of 8 pictures equal to `sbp/f_q17`. Frame 39.89 ms, emulation 38.98 ms, vector units 22.84 ms, render 22.85 ms. PASS.
  - Rule: the emulation thread is the limit of the frame. A shorter VU path gives margin, but no frame gain. The `p_sel` adder is now the longest VU path.
- **K206 H2 step 1: a unit function that uses the global `g_cpu` instead of the argument has 16 % fewer loads** (2026-11-15, compiler output and board). But the emulation thread is 0.8 ms slower.
  - Cause of the loads (asm of unit 0021, clang 18, PGO): the compiler does not know that `c` and `g_ram` are different objects. After each store to the EE memory, it loads the EE registers and the budget from `c` again. It also does not remove the stores of a register that the next instruction writes again.
  - Change (fork, not committed): `Cpu &c = ee_state(c_in)` returns `g_cpu` (the only EE state, `system.cpp`). Static count in unit 0021: loads 9692 to 8126 (−16 %), stores 4904 to 4432 (−10 %), instructions 56360 to 58201 (+3 %). The compiler calculates the address of `g_cpu` again after each call (`adrp` and `add`).
  - `__builtin_assume(&c == &g_cpu)` gives the same code. `Cpu &__restrict c` gives almost no change (loads 9716).
  - Board (VU22, program `vu/ps2run-h2a`, the run variables of K200), 8 of 8 pictures equal, EE cycles equal. Emulation 39.76 ms (`ps2run-dl`: 38.98 ms), frame 40.22 ms. The change is correct, but slower. The fork is back at `51c2d84`.
  - The slow paths of the memory (`slow_ld32` and the other functions) read `g_cpu.r` and change `g_cpu.budget` (spin skip, `hw.cpp`). Thus a register copy in a local variable must write the changed registers and the budget to `g_cpu` before each slow path.
  - Rule: a small change to the alias information does not give a gain. A real H2 needs a register allocator in the generator. It needs the liveness of the GPRs, FPU and VU0 registers at each label and call. It writes the changed registers before calls, exits and slow paths, and loads the live registers after them. The generated code has more than 50 forms of lines (`c.r`, `c.f`, `c.vu0.vf`, `c.budget`).
- **K207 H2 step 2: GPRs and budget in local variables between two sync points make the emulation thread 1.5 ms slower. H2 gives less than M2 showed** (2026-11-15, compiler output and board).
  - Pass `cache_gprs` is on the fork branch `exp/h2-region-cache` (commit `b37a1a5`, option `--reg-cache` of `eerecomp`). It keeps the lower 64 bits of each GPR and the budget in locals in a straight part of a unit. Each label, branch, call and line with an unknown function is a sync point: the changed locals go back to `c` before it. The slow memory paths get two lambdas (`ld32_s` and the other functions). One writes the changed locals before the slow path, the other reads the budget again after it (spin skip).
  - Board (VU22, the run variables of K200): emulation 40.58 ms, with `[[likely]]` on the fast paths 40.51 ms (`ps2run-dl`: 38.98 ms). 8 of 8 pictures equal, EE cycles equal. The program has 47 MB instead of 27 MB (the code of the slow paths).
  - A straight part has about 5 instructions, because the MIPS code has many branches. Thus the locals save few loads, and the sync points add stores.
  - K206 and K207 show that a load of an EE register from `c` is an L1 hit. It costs almost the same as an ALU instruction on the A53. The estimate of M2 (5 to 8 ms, K199) is too high.
  - Rule: H2 can give a gain only with registers across branches and labels (liveness in the generator, the branch lines also with locals). Expected gain: small (Estimate), because the K206 change with 16 % fewer loads gave no gain. H2 stops here. The fork `main` stays at `51c2d84`.
- **K208 `gs_texc` PUPD: a waiting write update was lost in F_VICT, and the line kept old data. This was the cause of the 9 different words of SU_FAST (K200)** (2026-11-16, simulation).
  - Method: full frame `f1.stim` with SU_FAST 0 and 1. A log of all memory writes and of all texel quads of the texture cache of `gs_core` (scratch debug code, not committed).
    The first different word is a pixel write of a feedback sprite (the texture is the frame, overlap mode), not a tile write. The texel quad of the pixel had an old word (`366339`) 410 ns after the write of the new word.
  - A check in `gs_core_tb` compared each texel of the cache with the memory model at the input and at the output of the quad. It found 0 old words outside of these two times. Thus the cache gave old data only with a lost update.
  - Sequence in `gs_texc` (WUPD, PUPD, TEX_LINE): a write comes in the clock of a fill response and waits in `pu`. The next write into the line comes in the next clock and waits in `pu` too. In the clock after it, the fill unit is in F_VICT for a new miss in the same set. `m_way` is still the way of the fill before, and it was equal to the way of the update. The rule "not the line of the fill in progress" then dropped the update. F_VICT selected another way, thus the line stayed valid with the old word.
  - Fix: the rule uses `m_way` only in F_FILL and F_DONE. If F_VICT selects the way of the update, the update writes the old line, and the fill writes all words of the line after it.
  - Results: full frame (VU19 generics without COV2), SU_FAST 0 and 1: memory equal (md5 `7d0cd402`), 7967244 and 7827618 clocks (−1.75 %), 0 old texels. SU_FAST with COV2: 7684471 clocks, memory equal (COV2 only: 7825355, −1.80 %). `gs_texc_tb`: the 22 configurations and a new one with `WR_RUN=16` (runs of writes into one line) PASS. The random tests did not find the error before the fix. WR_RUN gives more waiting updates. But the sequence needs a fill, a run of writes and a miss in the same set with the old way.
  - The error is also possible without SU_FAST. All bitstreams with `GS_TEX_LOOK` > 0 (PUPD, for example VU19 and VU22) have it. The timing decides if a frame shows it. The 8 pictures of the board test did not show it.
  - Rule: a register of a state machine is valid only in the states that write it. A test that changes only the timing (here SU_FAST) and compares the memory finds such errors.
- **K209 VU23 (VU22 values with `GS_TT_SUFAST=1` and the fix of K208) does not route** (2026-11-16, place and route report). SU_FAST adds 5530 LUTs, and the routing congestion stops the router.
  - Placement: 181951 CLB LUTs (79.0 %) against 176421 (76.6 %) for VU22. Block RAM is equal (286 tiles).
  - The router estimated the congestion level 6 (global, short and timing). After 84 minutes, 14546 signals were not routed (`Route 35-162`), and `route_design` stopped with 14519 node overlaps.
  - The gain of SU_FAST is 1.8 % of the GS clocks (K208). This is less than the frame time gain of other candidates. Thus SU_FAST stays off (`GS_TT_SUFAST=0`) until the GS has less area.
  - Reports: `firmware/build/zcu106/vu23/` (use of the resources and the congestion part of the route log).
- **K210 VU24 (VU22 values and the fix of K208) is correct on the board. The frame time does not change** (2026-11-16, route report and board).
  - Route: WNS −0.501 ns (GS clock, 5234 failing endpoints), −0.547 ns (VU clock), −0.099 ns (`clk_pl_1`), 176284 LUTs. VU22: −1.024 ns, −0.623 ns, −0.336 ns, 176421 LUTs.
  - Board, fight (`sbp/gamel.sh v24 vu/ps2run-dl PS2_VU0_MACRO_FLAGS=0 PS2_VIF_THREAD=1 PS2_VU1_FPGA=1 PS2_GS_FPGA_ASYNC=1 PS2_SPU2_THREAD=1`), 8 of 8 pictures equal to `q17`, EE cycles equal (55545375724). Frame 39.91 ms (VU22: 39.89 ms), emulation 38.95 ms, vector units 22.65 ms, render 22.82 ms.
  - The fix has no cost in area or timing. The differences in WNS come from the placement.
- **K211 H1: Linux cannot set the A53 clock to 1333 MHz. The APLL comes from the FSBL of the SD card** (2026-11-16, board).
  - The ZCU106 has a XCZU7EV with the speed grade -2. The A53 clock can be 1333 MHz. The PS configuration of the base system sets 1200 MHz (APLL VCO 2400 MHz, divider 2).
  - Test: a DTB with a fifth OPP of 1333333320 Hz (overlay on `cpu_opp_table`). cpufreq shows the OPP and accepts `scaling_setspeed` 1333333. `cpuinfo_cur_freq` stays 1199999, and the clock tree shows `apll` and `acpu` at 1199999988 Hz.
  - Thus the kernel does not change the APLL. A change in the PS configuration of `zcu106_hdmi_gs.tcl` also has no effect, because the FSBL in `BOOT.bin` of the card sets the PS clocks.
  - Possible paths: a `BOOT.bin` with an APLL of 2666 MHz (change of the SD card, decision of the user). Or a change of the APLL at run time through the PMU firmware (the CPU first goes to the DPLL). Both are not done.
- **K212 A1: area of VU24 for each unit. The GS and VU1 use 151.8 k of 176.3 k LUTs** (2026-11-16, `report_utilization -hierarchical` of the placed checkpoint).

  | Unit | LUTs | FFs | RAMB36 | DSP |
  |---|---:|---:|---:|---:|
  | `gs_ttile` (2 texture paths, each with `gs_texc` 3.1 k to 3.8 k and `tex` 2.1 k) | 27901 | 14527 | 32 | 72 |
  | `gs_tri_dda` (of it 2 COV2 units with 6.2 k LUTs and 48 DSP each) | 25067 | 25332 | 0 | 146 |
  | `vu1_core` (of it `vu_fmac` 11.9 k, `vu_flags` 5.1 k, lower unit 8.1 k) | 35129 | 16932 | 66 | 16 |
  | `gs_pcache` (on-chip GS memory, 11.5 k LUTs outside of the store) | 17587 | 4909 | 128 | 0 |
  | `gs_tile` | 8137 | 7847 | 0 | 0 |
  | Other parts of `gs_core` (`spr_uv` 5.5 k, `tri` 4.8 k, `tcache` 3.7 k, `line`, `alx`, `tex`, `vertex`, `xfer`, `pixel`, counters) | 34580 | 19988 | 4 | 32 |
  | HDMI TX, PHY, frame buffer read, smartconnects (`gs_axi` 5.8 k) and the rest | 24505 | 35400 | 8 | 1 |

  - The second COV2 unit costs 6.2 k LUTs and 48 DSP for 1.8 % of the GS clocks (K200). It is the first candidate when a unit needs area.
  - The frame time comes from the emulation thread (38.95 ms of 39.91 ms, K210). The vector-unit thread (22.65 ms) and the render thread (22.82 ms) wait. Thus more area for VU1 or the GS (V1, G-P, G-S) does not make the frame shorter now.
- **K213 H6: the hot IOP blocks are compiled ahead of time** (2026-11-16, fork `e19572d` and `7956862`, x86 run, unit test and board). The emulation thread is about 0.9 ms faster, the state of the machine does not change.
  - Method (`docs/iop-aot.md` of the fork): a run with `PS2_IOP_DUMP=<file>` writes the IOP memory and the counts of the block entries. `scripts/iop_aot.py` compiles the hot blocks to C++ (`generated/<game>/iop_blocks.cpp`, not in git). A block continues through branches that are not taken and stops at the first taken branch (64 instructions or less).
  - The interpreter runs a block only under three conditions. The entry is not a delay slot, the budget covers the block, and the words in memory are the words of the profile. After a load or a store that reaches hardware, the block stops when a thread switch waits, as the interpreter does. Thus the IOP timing stays the same. `PS2_IOP_AOT_OFF=1` disables the blocks.
  - GoW2 fight (x86, `build/native-gow2`): 1802 blocks cover 99.5 % of 27.5 M block entries (12.9 words for each block). EE cycles 55545375724 (equal to the board), 8 of 8 pictures equal. The state at frame 11200 (`--save-state`, 46 MB) is equal with and without the blocks. A mutant in the hottest block (`0x00045948`) changes the state.
  - Unit test `scripts/test_iop_aot.py` (random programs, small budgets, watch stores, scratchpad loads, pending switch): 6 x 3000 trials, 0 failed. 7 of 7 mutants of the generator fail the test (two needed edge values in the registers and immediates).
  - Board (VU24, the run variables of K200, `sbp/gamel.sh`, blocks from the x86 dump in `generated/gow2-v6`). All runs: 8 of 8 pictures equal to `q17`, EE cycles equal (55545375724).

    | Program | Blocks | Frame | Emulation thread |
    |---|---|---:|---:|
    | `vu/ps2run-ia` (`e19572d`) | off (`PS2_IOP_AOT_OFF=1`) | 40.07 ms | 39.35 ms |
    | `vu/ps2run-ia` | on, two runs | 39.81 ms, 39.82 ms | 38.72 ms, 38.57 ms |
    | `vu/ps2run-ib` (`7956862`) | off | 40.17 ms | 39.48 ms |
    | `vu/ps2run-ib` | on, two runs | 39.80 ms, 39.83 ms | 38.45 ms, 38.64 ms |

  - The gain is less than the estimate of 2 to 3 ms. x86 count: 96 % of the IOP instructions run in blocks. Thus the instructions are not the cost now. PMU profile of `ps2run-ia` (`sbp/psamp2.sh`, 40 s) on the emulation thread: blocks 3.1 %, `iop::execute` 2.9 %. Also the `memcmp` of the code check 2.2 %, SPU2 4.1 %. Fork `7956862` removes the `memcmp`: each block compares its code with 64-bit loads, and the hash table holds pc, length and function.
  - `PS2_IOP_LOAD=1` (frames 11100 to 11200, `ps2run-ia`): `sync_iop` 5.42 ms with the blocks, 5.35 ms without them. The two runs have different IOP loads in the windows. The totals of the thread are the better measure.
  - The frame changes by only 0.35 ms, because the emulation thread (38.5 ms) is now below the frame (39.8 ms). The frame waits for other parts (render fences).
  - Rule: measure the time of the dispatch, not only the share of the instructions. A block of 13 instructions is fast, but a lookup and a library call for each block cost almost the same.
- **K214 H5: the FPGA copy of the VIF1 DMA data gives no gain. The EE would wait as long as the copy takes** (2026-11-16, x86 count, analysis).
  - `Ring` (`runtime/src/gs/queue.cpp`) is a ring in cached CPU memory between the emulation thread and the VIF thread. The FPGA does not read it.
  - Count (x86, frames 9500 to 11200, temporary counter, not committed): 3400 VIF1 DMAs, thus 2 for each frame. They have about 7 MB for each frame (3.5 MB for each DMA).
  - An FPGA copy must end before the EE continues (K181: the EE can change the data). At about 2 GB/s, the EE waits about 1.8 ms for each DMA. This is about the time of the memcpy now (7.6 % of the emulation thread, K190).
  - Other possible path (not done): the VIF thread reads the data directly in the EE memory. `mprotect` keeps the source pages read-only until the VIF thread has read them. With 2 DMAs for each frame, the system calls are few. But the shadow parse of `vif::transfer_words` on the emulation thread must then skip the UNPACK data, else the cache misses only move. First measure the load of the VIF thread on the board.
- **K215 The emulation thread was the limit of the GoW2 fight until H6. The fences and the VU thread do not stop it** (2026-11-16, board VU24, `vu/ps2run-ib`). K217 corrects the limit after H6.
  - The pictures of `sbp/gamel.sh` (each 300 frames, 6 in the window) cost about 220 ms each, thus 0.65 ms for each frame. For frame times, use `sbp/gamen.sh` (the same run without pictures).

    | Run (`gamen.sh`) | IOP blocks | Frame | Emulation thread |
    |---|---|---:|---:|
    | `no` | off | 39.75 ms | 39.47 ms |
    | `na`, `nb` | on | 39.38 ms, 39.30 ms | 38.54 ms, 38.47 ms |

  - Fences: the present thread waits 30 ms for each display frame (`fence wait 71.6 s` for 2400 frames). The render thread does not wait for it. With `PS2_GS_FPGA_VERBOSE=1`, the flip wait (`kMaxJobs`) is 0.008 ms on average (maximum 0.076 ms). The ring writes to the FPGA take 33 ms of each frame on the render thread.
  - Queues (`PS2_QUEUE_STATS=1`): the VU ring has 0 producer stalls. `sync_vu_thread` has 0 calls in the frames 9500 to 11200 (temporary counter, not committed).
  - Scheduler (`sbp/sched.sh`, `/proc/<pid>/task/<tid>/schedstat` for 30 s): the emulation thread runs 98.3 % of the time. It waits 15 ms in the run queue and sleeps 248 times. `sbp/wsamp.py` (state of the thread each 0.5 ms): 43795 of 43844 samples are R, 49 are S (futex).
  - With VU1 in the FPGA, there is no VIF thread (`start_vu_thread`): the VU thread runs VIF1. It is busy 56 % of the time. PMU profile (`pa.samp`): `vu1fpga::data` 17 %, `gs::queue::post` and its `memcpy` 27 %, VIF `execute` and UNPACK 39 %.
  - PMU profile of the emulation thread (39.3 ms for each frame):

    | Part | Share | ms for each frame |
    |---|---:|---:|
    | EE code (`gen::`) | 65.9 % | 25.9 |
    | IOP (blocks, `iop::execute`, HLE) | 9.6 % | 3.8 |
    | VIF1 shadow and DMAC (`vif::transfer`, `run_chain`) | 8.6 % | 3.4 |
    | Copy into the VU ring (`post_batch`, `Ring::put`, `memcpy`) | 8.3 % | 3.3 |
    | SPU2 (emulation side) | 4.1 % | 1.6 |

  - The VIF1 parts (6.7 ms) are the largest part after the EE code. The shadow parse (`run_dry`) is already a fast path (about 27600 commands for each frame). The copy moves about 7 MB for each frame (K214).
  - Rule: a gain on the thread that is the limit is a gain on the frame. K217 shows how to find this thread.
- **K216 Zero-copy of the VIF1 DMA data with `mprotect` gives no gain. The system calls cost more than the copy** (2026-11-16, x86 and board VU24, temporary probe in `dmac.cpp`, not committed).
  - Probe: at the end of each VIF1 DMA, merge the source pieces in the EE memory. Then make the full 4 KiB pages read-only and make the pages of the DMA before writable again. A `SIGSEGV` handler counts the writes of the EE.
  - For each VIF1 DMA (about 2 for each frame): 1550 pieces, 1.7 MB, 1300 merged intervals. Only 0.86 MB are on 220 full pages in 44 runs. 0.43 MB are on pages that the DMA shares with other data.
  - With protection of the partial pages, the EE writes into about 37 pages before the next DMA: other data on the same page. With full pages only: 0 writes. Thus a zero-copy is correct for the full pages, if the pages are writable again after the VU thread has read them.
  - Cost on the board (`vu/ps2run-zc`, `sbp/gamen.sh`): `mprotect` and the release take 1.27 ms for each DMA (about 14 µs for each call). Frame 41.77 ms with the probe, 39.31 ms without it.
  - The copy that zero-copy removes: at most 0.86 MB for each DMA (about 0.8 ms). Runs of 8 pages or more hold only 0.45 MB (9 runs). With these runs only, the net gain is at most about 0.4 ms for each frame. But the change needs a signal handler and a release after the VU thread.
  - Result: rejected. A better path for the copy (3.3 ms, K215) is a helper thread. It copies the pieces into the VU ring while the emulation thread does the shadow parse (3.4 ms) of the same DMA. The emulation thread waits for the helper only at the end of the DMA, before the EE continues (K181).
- **K217 Copy thread for the VIF1 data: the emulation thread is 0.6 ms faster** (2026-11-16, fork `9261945`, x86 and board VU24, `vu/ps2run-vc`). But the frame stays at 39.3 ms. The render path to the FPGA GS is now the limit.
  - `PS2_VIF_COPY=1`: pieces of 512 bytes or more of a VIF1 DMA from the EE memory go to a copy thread (`gs::queue::Ring::start_copier`). The EE does not run during the DMA (`PublishVif1` in `dmac.cpp`). A batch is published only after its copies are done, a full batch one batch later.
  - x86: state at frame 11200 equal with and without the copy thread. Board: 8 of 8 pictures equal to `q17`, EE cycles equal.

    | Run (`gamen.sh`, `vu/ps2run-vc`) | Copy thread | Frame | Emulation thread |
    |---|---|---:|---:|
    | `vo`, `s2` | off | 39.33 ms, 39.30 ms | 38.65 ms, 38.96 ms |
    | `vn`, `vm`, `s1` | on | 39.30 ms, 39.28 ms, 39.29 ms | 37.86 ms, 38.26 ms, 37.96 ms |

  - The producer waits for the copies 0.25 ms for each frame (`PS2_QUEUE_STATS=1`, 619 ms in the run). The emulation thread runs alone on CPU 0 (`sbp/irq.py`).
  - Cause of the constant frame: `time_frames` (`system.cpp`) calls `gs::flush_and_wait()` at the start and at the end of the window. Thus the frame time is the maximum of the emulation and the render path. The render ring had 0 sleeps of its consumer (`PS2_QUEUE_STATS=1`, K215 runs): the render thread always has work. It waits in `gsfpga_gif_write` for space in the FPGA ring (about 160000 sleeps in 30 s, `sbp/sched.sh`).
  - Since H6 (K213), the emulation thread (38 ms) is below the render path (about 39.3 ms). The gain of H6 on the frame (0.4 ms) stopped at this limit.
  - Rule: when a gain on a thread does not change the frame, look at the queue stats. A consumer with 0 sleeps is the limit.
- **K228 H10: profile of the emulation thread with inlined functions. Two CPU changes gave no frame gain, because the FPGA path sets the frame (39.28 ms)** (2026-11-21, board VU24, fork `d3489ef`, `vu/ps2run-cs`).
  - Method: a second build of the board program with `-gline-tables-only` has the same `.text` (md5 equal). `llvm-symbolizer --inlining` on it gives the inlined function of each PMU sample (`vb/perfsamp`, 30 s, 2000 Hz, run variables of K217).
  - Emulation thread (59114 samples), by area:

    | Area | Share |
    |---|---:|
    | Generated EE code (`gen::unit_*` without the inlined functions) | 28.9 % |
    | VU0 macro operations (`vu.hpp`, inlined) | 21.0 % |
    | Memory access (`memory.hpp`: `fast`, `ld32`, `st128` and the others) | 13.4 % |
    | FPU (`fpu.hpp`) | 5.8 % |
    | VIF1 dry run (`run_dry`) | 5.4 % |
    | Library calls (memcpy of `transfer_words` and `copy_in`) | 3.7 % |
    | SPU2 join (the emulation thread waits for the worker of the tick) | 3.6 % |
    | IOP interpreter and IOP AOT blocks | 4.2 % |
    | VIF other, queue, DMAC, ring wait, other | 13.9 % |

  - The hottest place of the generated code is a chain of dependent `ld32` (a list walk of the game). The A64 code has 3 to 4 instructions for each EE load. Thus the time there is the latency of the DDR, not the generator.
  - `run_dry` has 41 % of its samples on the load of the command word. The DMA data is cold.
  - Change H10a: a prefetch into the L2 cache 2 KiB ahead of the VIF1 dry run. Also a spin of the SPU2 worker (about 100 us) before its sleep. Board, 2 runs each against `vu/ps2run-cs`: emulation 38.15 and 38.54 ms against 37.84 and 38.10 ms. No gain. Not kept.
  - Change H10b: MADD and MSUB with one exponent check for the product and the sum (one `umaxv` less). `ps2vumacrotest` PASS under qemu. Board, 3 runs each: emulation 37.77 ms against 37.85 ms (mean), within the noise. Not kept.
  - Change H10c (not on the board): the flags of the macro operations through a cold function with the result as a value. The spills of `q` registers to the frame in `gen::unit_0023` went from 292 to 212. `ps2vumacrotest` PASS. Not kept, because the CPU does not set the frame.
  - All runs: frame 39.28 to 39.35 ms, EE cycles 55545375724. The frame does not follow the emulation thread (37.7 to 38.5 ms). This agrees with K217: the FPGA path (GS in the early half, VU1 in the late half) sets the frame.
  - Rule: a CPU change gives a frame gain only when GS and VU1 are faster too. Measure a CPU change with 3 runs or more: the noise of the emulation thread is about ±0.4 ms.

- **K229 A2: area study of VU24. About 16 k LUTs can go with a small or medium effort** (2026-11-21, placed checkpoint of VU24, board counters of K219, HDL). All candidates together give about 41 k LUTs.
  - Report: `report_utilization -hierarchical -hierarchical_depth 12` on `design_1_wrapper_placed.dcp` of VU24 (same totals as `firmware/build/zcu106/vu24/`). The table of the candidates is in `PLAN_PERFORMANCE.md` section 15.
  - Dead logic: with `SPR_FIXED`, `spf_c` is 1 for each textured SPRITE. `ts_start = is_sprite and tex_ok_c and not spf_c` is then always 0, and the kind `K_TSP` cannot occur (`gs_core.vhd`, the latch of `pk`). Thus `gs_sprite_uv` (5473 LUTs, 4 RAMB36, 2 DSP) has no function. Vivado keeps it, because `pk` is a register.
  - `gs_tri` gets only a flat TRIANGLE without texture that does not go into the tile path (`t_start`). `gs_tri_dda` has the input `i_iip` and does the other triangles.
  - Board counters of the fight (VU24, `sbp/m11c1.cnt`, for each frame): 204551 line fills of the texture lanes of `gs_ttile`. The texture cache of the pixel path has only 536 line fills. Primitives with the overlap rule are in work in 5.9 % of the GS clocks.
  - `gs_axi` (5770 LUTs) joins 4 masters to S_AXI_HP2_FPD. S_AXI_HP0_FPD (free since `GS_NO_RX=1`), S_AXI_HPC0_FPD and S_AXI_HPC1_FPD are not used.
  - Rule: before a removal, prove in the HDL that the unit cannot start with the build values. A unit with a start signal from a register stays in the netlist also when the start cannot occur.
- **K230 A2a to A2c in VU25: 15.1 k LUTs less, frame −0.26 ms. V5 does not fit** (2026-11-21, simulation, route, board, OOC).
  - A2a, A2b: with `SPR_FIXED` the generate `g_no_spr_uv` replaces `gs_sprite_uv`. With `TRI_FIXED` the generate `g_no_tri` replaces `gs_tri`, and `use_iip` is 1 for each TRIANGLE.
  - A2c: build value `GS_AXI_DIRECT=1` (needs `GS_NO_RX=1`). The PS ports keep the reset width of 128 bits: the FSBL of the SD card writes no AFIFM register (`psu_init_gpl.c`). The coherent ports HPC0 and HPC1 get AxUSER 0, thus the accesses do not snoop.
  - VU25 (values of section 3.2 and `GS_AXI_DIRECT=1`): 161212 LUTs (VU24: 176284), 282 BRAM tiles (VU24: 286). WNS −0.406 ns (GS clock) and −0.186 ns (VU clock).
  - Board, fight (`sbp/gamel.sh v25 vu/ps2run-cs` with the run variables of `h10/ab.sh`): 8 of 8 pictures equal to `q17`, EE cycles equal (55545375724), CORE_STATUS without flags. Frame 39.02, 39.03 and 39.02 ms (`h10/ab.sh v25`, VU24: 39.28 to 39.29 ms).
  - OOC of `vu1_dual` (EXACT false, LEAN, 150 MHz): 101915 LUTs, WNS −1.857 ns. Each core with SPEC has about 49.3 k LUTs. The largest parts are `vu_fmac` (14.6 k), `vu_lower` (18.7 k) and `vu_flags` (6.0 k). `vu_efu` has 1.2 k. The own logic of `vu1_dual` is only about 2 k LUTs.
  - Thus the speculation costs about 15 k LUTs in each core (core without SPEC: 34.7 k, K202). V5 shares only `vu_fmac` and `vu_efu`: 2 × 33.5 k + 15.8 k = about 83 k LUTs, about +48 k against one `vu1_core`. The Estimate of +12 k in section 13.2 did not include the speculation.
  - Rule: an Estimate of a multi-thread unit must include the speculation or the dependence rule. Without it the second thread cannot start safely (K201).
- **K231 SU_FAST routes in VU26 with the area of A2. Frame 38.67 ms, −0.35 ms against VU25** (2026-11-21, route and board).
  - VU26: the values of VU25 and `GS_TT_SUFAST=1`. 166817 LUTs (72.4 %, VU25: 161212), 282 BRAM tiles. WNS −0.397 ns (GS clock), −0.246 ns (VU clock). VU23 (SU_FAST at the area of VU24) did not route (K209).
  - Board, fight (`sbp/gamel.sh v26 vu/ps2run-cs`, run variables of `h10/ab.sh`): 8 of 8 pictures equal to `q17`, EE cycles equal (55545375724), CORE_STATUS without flags.
  - Frame 38.77, 38.67 and 38.62 ms (`h10/ab.sh v26`, 3 runs). VU25: 39.02 to 39.03 ms. Thus a GS gain of 1.8 % gives a frame gain. The emulation thread is at 37.9 to 38.3 ms.
- **K232 G-S1: a PRIM write with the same value ends most tile chains. `CH_PRIM` keeps the chain and gives −3.0 % GS clocks** (2026-11-21, dump analysis, simulation).
  - Dump: fight frame 10500 again (host run from `sbp/s8900.state` with `--save-state 10499:<file>`, then `PS2_GS_DUMP`, `gsdcut.py <dump> <out> 0 1`, `core_stimulus`). The run must go 1 frame past the frame of `--save-state`, else it does not save.
  - The frame has 117045 draws. About 3640 of them follow a register write that ends the chain (`brk.py`, scratch). 3276 of these writes are only PRIM with the value that PRIM has. GoW2 sets the PRE bit of the GIF tag of each strip.
  - Only about 210 transitions change a value of the context. Thus a context copy with each primitive (step A of section 7.4 of `PLAN_PERFORMANCE.md`) has a small effect for this frame.
  - Design (generic `CH_PRIM` of `gs_core`, build value `GS_TT_CHPRIM=1`): `prim_sh` is a copy of PRIM. In TT_CW and in the setup pipe the core also pops a PRIM write with `pop_data(10 downto 0) = prim_sh` (`hd_peq`). `gs_vertex` gets the write as before.
  - Full frame (`gs_core_tb`, generics of VU26, `MEM_READY=0`, `PERF_CLASS`): 7978065 to 7740682 clocks (−2.98 %). Memory md5 equal (`383b265d`).
  - Probe T: the tile triangles are in work in 60.6 % (base) and 62.5 % of the clocks. The gaps of 20 to 300 clocks go from 4880 (394 k clocks) to 2582 (164 k clocks). 130 gaps above 1000 clocks keep 1.46 M clocks: other primitives and IMAGE transfers.
  - `core_random`, the 48 cases of the features 4096, 4127, 8192, 8273, 20480 and 20511 with `CH_PRIM`: 48 PASS. `CORE_SPR_GEN` of `make sim` has `-gCH_PRIM=true` now.
  - Bitstream VU27 (VU26 and `GS_TT_CHPRIM=1`): 166885 LUTs (+68). WNS −0.592 ns with 3597 endpoints (GS clock) and −0.312 ns (VU clock). VU26 had −0.397 ns. It is a measurement bitstream (Route).
  - Board (fight, `vu/ps2run-cs`): `sbp/gamel.sh v27` gives 8 of 8 pictures equal to `sbp/f_q17`, EE cycles 55545375724 equal and `CORE_STATUS` flags none. `h10/ab.sh v27` (3 runs): 38.29, 38.25 and 38.47 ms for each frame (VU26: 38.62 to 38.77 ms). Thus −0.35 ms (−0.9 %).
  - The GS clocks go down by 3.0 %, but the frame goes down by only 0.9 %. The emulation thread (37.7 to 38.4 ms) is near the frame time. Thus the GS is not the only limit.
- **K233 G-S2: aligned PSMCT32 IMAGE transfers through the tile lane (`XF_TILE`). The full frame sim has a large upload at the start that the game does not do** (2026-11-21, simulation).
  - The stimulus of a frame starts with the GS memory of the saved state: one PSMCT32 transfer of 1024 x 1024 pixels (262144 quadwords). This transfer is not work of the game. It costs about 1.05 M clocks at 1 pixel each clock.
  - Thus the full frame clocks of K232 (7.74 M) include about 1.05 M clocks of this upload. The game work of frame 10500 is about 6.7 M clocks.
  - The real IMAGE transfers of frame 10500: 12 PSMCT32 transfers with DSAX and RRW multiples of 4 (120064 pixels) and 6 PSMT4 transfers. The PSMT4 transfers are aligned to 32, thus `XF_GROUP` writes them already with 4 pixels each clock.
  - Design (generic `TILE32` of `gs_xfer`, `XF_TILE` of `gs_core`, build value `GS_XF_TILE=1`): a quadword holds the pixels x to x + 3 of one row. These are 4 words of one tile of 8 words. A FIFO of 4 entries holds the tile writes.
  - Tile miss: `gs_xfer` writes the 4 words of the head entry through the word port. These writes load the page in `gs_pcache` (read-modify-write). The core sends a tile write only with an empty word FIFO, and after a word write only when `i_ti_quiet` is '1'.
  - The memory model of `gs_core_tb` now also ends a tile miss at a word write into the page of the miss.
  - Short sim (first 270000 lines of the stimulus, `MEM_READY=1`, random ready and misses): memory equal, 13972 tile misses. 2035154 to 1020129 clocks, mostly the upload.
  - Full frame (`gs_core_tb`, generics of VU27, `MEM_READY=0`, `PERF_CLASS`): 7740682 to 6864158 clocks (−11.3 %), memory equal. Without the upload (about −786 k clocks) the gain is about 90 k clocks, about −1.3 % of the game work (Estimate).
  - `make sim` (quick set) with `-gXF_TILE=true` in `CORE_SPR_GEN`: 342 PASS lines, 0 FAIL.
  - Bitstream VU28 (VU27 and `GS_XF_TILE=1`): 168208 LUTs (+1323). WNS −0.932 ns with 4829 endpoints (GS clock), −0.709 ns (VU clock) and −0.351 ns (`clk_pl_1`). The worst paths are in the line lane of `gs_pcache` and in `gs_core`, not in `gs_xfer`. It is a measurement bitstream (Route).
  - Board (fight, `vu/ps2run-cs`): `sbp/gamel.sh v28` gives 8 of 8 pictures equal to `sbp/f_q17`, EE cycles equal and `CORE_STATUS` flags none. The fence wait goes from 53.4 s (VU27) to 46.1 s in 2400 frames. `h10/ab.sh v28` (3 runs): 38.32, 38.23 and 38.21 ms (VU27: 38.25 to 38.47 ms).
  - Result: no frame gain above the noise (±0.4 ms). The emulation thread needs 37.7 to 37.9 ms, and the frame is about 0.4 ms more. Thus the emulation thread is the limit of the frame now, not the GS.
  - Rule: a GS step without a faster emulation thread gives no frame gain. TFTP keeps VU27, because VU28 has the worse timing. With the faster program of K235, VU28 gives 0.05 to 0.10 ms.
- **K234 H3 and the VU0 macro operations: the flag code of the macro operations made a stack round trip. Without it the emulation thread is 0.94 ms faster** (2026-11-21, board VU28, fork `232392b`).
  - H3 (wait loops of the game) stays complete with K198 and K199. A new profile (`h10/prof2.sh`, 30 s, 2000 Hz, `build/a64-pwg` with `-gline-tables-only`, the same `.text` as `vu/ps2run-cs`) shows waits of the runtime, not of the game.
  - `Ring::wait_copies` (the producer waits for the copy thread of `PS2_VIF_COPY=1`) had 4.4 % in the first profile and 0.6 % in the second. Without the profiler the waits are 114 ms in the full run (about 0.05 ms for each frame, 90 % in `seal`). The value changes with the load of the 4 cores. Not a stable lever.
  - The SPU2 worker join (`PS2_SPU2_THREAD=1`): 2 to 3 % of the emulation thread. A tick waits for the render of the tick before it, and each SPU2 register access waits for the render. Not changed.
  - The VU0 macro operations are about 21 % of the thread, spread over thousands of inlined places. Each operation had two extra memory steps: `arith4` gave the result by reference to `macro_flags`. Thus the result went through the stack also with `PS2_VU0_MACRO_FLAGS=0`.
  - Change 1 (fork `de70827`): the result stays a vector value, and the flag code is inlined behind the branch. In the generated units: 134 k instructions less, q-register stores to the stack 1360 to 189, loads 2597 to 482. A cold function call (H10c of K228) was worse: 4782 stores, because the caller keeps its vector registers on the stack.
  - Change 2 (fork `232392b`): FTOI0, FTOI4, FTOI12 and FTOI15 with FCVTZS and fraction bits on four lanes. The absolute value is first cut at the largest finite float, thus an exponent of 255 saturates. `ftoi` was the hottest single macro function (0.6 %).
  - Test: `ps2vumacrotest` with the new part "ftoi" PASS (qemu-aarch64 and x86 AVX2). A mutant without the cut fails it (898 of 102532 cases).
  - Board (`sbp/gamel.sh mf1 vu/ps2run-mf`): 8 of 8 pictures equal to `sbp/f_q17`, EE cycles equal, `CORE_STATUS` flags none. `h10/ab.sh mf vu/ps2run-cs vu/ps2run-mf` (3 runs each, in turn):

    | Program | Frame | Emulation thread (mean) |
    |---|---|---:|
    | `vu/ps2run-cs` (fork `d3489ef`) | 38.23, 38.24, 38.45 ms | 38.01 ms |
    | `vu/ps2run-mf` (fork `232392b`) | 38.07, 38.05, 38.06 ms | 37.07 ms |

  - Result: emulation thread −0.94 ms (−2.5 %), frame −0.25 ms. The frame is now about 1 ms above the emulation thread. Thus the FPGA path is a limit again too.
  - Rule: an inlined helper that takes a vector value by reference forces the value to memory. Give vector values to inlined code as values.
- **K235 VU0 macro add and multiply: one range check of the result replaces the checks of the inputs. The emulation thread is 0.70 ms faster, the frame does not change** (2026-11-21, boards VU28 and VU27, fork `1539a1b`).
  - Before: `mul4` and `add4` examined the exponents of the two inputs before the float operation (17 instructions for a multiply). `cut` made a mask for each of the two operands.
  - Now: the float operation runs first. An input exponent of 255 gives an infinity or a NaN on the A53. An overflow gives the largest finite float in the mode "round toward zero". Thus a result exponent of 254 or more sends the operation to the exact form.
  - `cut` now uses the absolute exponent difference (UABD on the bytes of the operands without the sign bit) and one mask for the smaller operand.
  - Hot path of a probe (clang 18, `-mcpu=cortex-a53`): add 32 to 24 instructions, multiply 17 to 7. The generated units have 29 k instructions less.
  - Test: `ps2vumacrotest` PASS on the ZCU106 (40 M pairs), under qemu-aarch64 (100 M pairs) and on x86 AVX2. Four mutants of the new code fail it.
  - Board: 8 of 8 pictures equal to `sbp/f_q17`, EE cycles equal, `CORE_STATUS` flags none. `h10/ab.sh` with `vu/ps2run-mf` (fork `232392b`) against `vu/ps2run-ct` (fork `1539a1b`), 3 runs each, in turn:

    | Bitstream | Program | Frame | Emulation thread |
    |---|---|---|---|
    | VU28 | `vu/ps2run-mf` | 38.07, 38.06, 38.15 ms | 37.15, 37.05, 38.05 ms |
    | VU28 | `vu/ps2run-ct` | 38.06, 38.06, 38.06 ms | 36.37, 36.39, 36.43 ms |
    | VU27 | `vu/ps2run-mf` | 38.17, 38.14, 38.17 ms | 37.08, 37.23, 37.09 ms |
    | VU27 | `vu/ps2run-ct` | 38.15, 38.11, 38.16 ms | 36.41, 36.69, 36.39 ms |

  - Result: emulation thread about −0.70 ms (37.10 to 36.40 ms). The frame stays at 38.06 ms (VU28) and at about 38.14 ms (VU27). Thus the FPGA path is the limit of the frame again, and the emulation thread is about 1.7 ms below the frame.
  - `XF_TILE` (K233): with the faster program, VU28 is 0.05 to 0.10 ms below VU27. The gain is real but small. TFTP keeps VU27 because of the timing of VU28.
  - Rule: a faster emulation thread gives no frame gain now. The next frame gain needs a faster FPGA path (GS and VU1).
- **K236 SPU2 worker: the emulation thread waits for the render because the EE skips its idle time. A job queue moves the wait, it does not remove it. Not kept** (2026-11-21, board VU27, fork `1539a1b`, `vu/ps2run-ct`).
  - Profile (`perfsamp`, 30 s, 2000 Hz): the emulation thread waits for the SPU2 worker in 5.1 % of its samples. The parts are 3.0 % at the next tick, 1.4 % at register writes and 0.7 % at register reads.
  - Cause: the EE skips its idle time (`hw.cpp`). The SPU2 ticks of this time come one directly after the other. A tick then waits for the render of the tick before it.
  - The render of one tick needs about 157 µs on the worker (10.3 % of one core). `render_voice` has 64 % of this time, the envelope 17 %, `decode_block` 8 %.
  - Experiment: a queue of 64 jobs in `TickWorker`. A tick does not wait. Only an access from outside waits for all jobs. This is correct, because the tick uses only the input ring and the transfer list of a core.
  - Evidence of the experiment: `PS2_DUMP_AUDIO` gives the same WAV file as before (7680044 bytes, equal md5). 8 of 8 pictures equal, EE cycles equal.
  - Probe counters of the experiment (2400 frames):

    | Access | Joins | Joins that wait | Wait time | Jobs in the queue at a wait |
    |---|---:|---:|---:|---:|
    | Read | 714020 | 5686 | 1612 ms | 4.4 |
    | Write | 251691 | 4985 | 494 ms | 1.0 |

  - After the start of a job, one job was in the queue for 53 % of the ticks, 2 to 7 jobs for 47 %.
  - The sound driver reads ENVX of all voices about 3.5 times in each frame. The first read (voice 0 of core 0) has 3236 of the read waits. It needs the state after all renders, thus it waits for the full queue.
  - The game also reads NAX of the voices 0 to 4 of core 1 one time in each tick (570 k reads). These reads almost never wait.
  - `h10/ab.sh sq` (3 runs each, in turn): emulation thread 36.39, 36.42, 36.39 ms without the queue and 36.32, 36.60, 36.24 ms with the queue. Frame 38.15 to 38.20 ms for the two programs. No gain above the noise.
  - Result: the change is not in the fork. The total wait is the render time of the ticks in the idle time of the EE. Only a faster render makes it shorter.
  - Rule: do not measure a wait at one call site only. If a later access needs the same result, the wait moves to that access.
- **K237 Cache study of the emulation thread: the hot code of the units does not stay in the caches. A hot function and a slow function for each unit make the emulation thread 2.73 ms faster** (2026-11-22, board VU27, fork `b57c8e1`, `vu/ps2run-p7`).
  - Idea of the user: reduce the program until it runs from the cache. The Cortex-A53 has 32 KiB L1I and 32 KiB L1D for each core, and 1 MiB L2 for the 4 cores.
  - New tool options: `perfcnt <pid> <file> <seconds> [events]` counts a list of raw PMU events. `perfsamp <pid> <file> <seconds> [hz] [event]` with a raw event takes one PC sample at each `hz` events.
  - Counters of the emulation thread (`vu/ps2run-ct`, 10 s of the fight): 0.57 instructions for each clock, 10.2 M L1I refills, 2.9 M L1D refills and 3.7 M L2 refills each second. The L1 TLB refills are 0.23 M (instructions) and 0.26 M (data) each second.
  - PC samples at the L2 refills: 70.6 % of the L2 refills of the emulation thread are in the units. 49.3 % of these have the PC at the start of a 64-byte line. Thus most of them are instruction fetches.
  - L2 refills of the other threads (samples): VIF thread 2.30 M, render thread 1.09 M (93 % in `gsfpga_gif_write`), copy thread 0.88 M each second.
  - Cause in the code: each memory access had a call of a slow path (hardware registers) in the unit. The call comes back into the unit. Thus the compiler kept no guest register in a host register across an access, and the code of the calls was between the hot instructions.
  - Fix (fork `b57c8e1`, `eerecomp --hot-split`): the generator writes a hot function and a slow function for each unit. The hot function has a guard at each access and no slow path call. It leaves with a tail call to the slow function, which starts again at the access. The slow function goes back to the hot function at the next entry label.
  - The hot function is `Cpu &__restrict c`. This is only correct because the hot function has no call without `c`: the runtime reads and writes the global `g_cpu` in a slow hardware read (idle skip of `hw.cpp`).
  - `PS2_NO_WATCH=1` removes the watch test of `PS2_WATCH` from the stores (a load and a branch for each store).
  - clang option `-mllvm -cgp-max-address-users-to-scan=1000000`: with the default limit of 100 users, clang kept about 40 addresses of guest registers in host registers and on the stack. `unit_0000`: 117260 to 110290 instructions, loads from the stack 3414 to 536. The two flags are in `firmware/recomp/cmake/aarch64-linux-gnu.cmake`.
  - GoW2 (`generated/gow2-v7`): 170443 accesses with a guard, 0 lines that leave the hot function. Hot functions 18.34 MiB (before 20.71 MiB), slow functions 15.62 MiB. The hot functions have 0 slow path calls (objdump).
  - A changed unit text needs a new PGO profile: the profile is bound to the hash of each function (K186). Profile `firmware/build/zcu106/recomp/pgo/gow2-fight-v7.profdata`.
  - Board, `h10/ab.sh p7` (3 runs each, in turn, EE cycles 55545375724 in all runs):

    | Program | Emulation thread | Frame |
    |---|---:|---:|
    | `vu/ps2run-ct` (fork `1539a1b`, K235) | 37.02, 37.09, 36.74 ms (mean 36.95) | 38.38, 38.24, 38.15 ms |
    | `vu/ps2run-sp3` (prototype of the split, script on the unit text) | 35.17, 34.65, 34.20 ms (mean 34.67) | 38.13, 38.11, 38.11 ms |
    | `vu/ps2run-p7` (fork `b57c8e1`, generator) | 34.55, 34.11, 33.99 ms (mean 34.22) | 38.12, 38.11, 38.11 ms |

  - The cgp option alone (old units, old profile): 36.65 to 36.33 ms (3 runs each, `h10/sp3.sum`).
  - Pictures: `sbp/gamel.sh p7a`, 8 of 8 pictures equal to `sbp/f_q17`, CORE_STATUS without a flag.
  - Tests of the fork: `tests/codegen_hot_split.py` (new, PASS). ps2autotests on aarch64 with `PS2_EERECOMP_FLAGS=--hot-split`: 54 PASS, 1 DIFF (`vu/lower/efu`, the known DIFF). `make check`: 19 PASS, 0 FAIL.
  - `make check` found two tests that did not compile since fork `2f4a65c` (the inline `queue::role`). Fork `2c5e216` corrects their stubs. `recomp-check.sh` now gives the tests the clang of `RECOMP_CLANG`, because the Xilinx environment has an older `clang++` in `PATH`.
  - Not kept: `__restrict` without the split (the hazard of `g_cpu`). Larger limits of the memory dependence, DSE and MemorySSA analysis of clang (no change of the code).
  - The frame time does not change (38.11 ms). The FPGA path (GS and VU1) is the limit.
  - Rule: after a change of the generator, check the hot functions for slow path calls with objdump, and make a new profile.
- **K238 Guest RAM at the host address 0: a memory access needs no array address, the emulation thread is 0.65 ms faster** (2026-11-22, boards VU27 and VU29, fork `2016604`, `vu/ps2run-p8`).
  - Measurement before (K237 program): each guest memory access of a hot function had 6 instructions. Two of them (`adrp` and `add`) made the address of the RAM array. These were 40.4 k instructions, 9.2 % of the hot code and 6.8 % of the PC samples in the units.
  - Fix: `PS2_RAM_HOST=0`. A constructor of `runtime/src/memory.cpp` maps the RAM at the host address 0 and the scratchpad at 0x70000000. The program has the link address 0x80000000 (`RECOMP_IMAGE_BASE`). Then a guest address is a host address.
  - A map at the address 0 needs root (`vm.mmap_min_addr`). The build needs `-fno-delete-null-pointer-checks`, because the guest address 0 is the host address 0.
  - Access after the fix: `add w9, w8, #off`, `lsr w10, w9, #25`, `cbnz w10, <slow>`, `ldr [x9]`.
  - Problem in the first build: the two guard tests (RAM, then scratchpad) were in an inline function `fast_ok()`. The emulation thread was slower (36.06 ms against 34.04 ms), with 11.5 M L1I refills each second against 8.9 M.
  - Cause: a front-end profile counts the branches of an inline function for all its calls together. Thus the scratchpad test was not cold at any access, and clang put its 4 instructions between the hot instructions of each access.
  - Solution: the tests are in the macros `PS2_HOT_MISS` and `PS2_HOT_MISS_ST`. Then each access has its own counters.
  - Size (GoW2, `generated/gow2-v7`, profile `gow2-fight-v8.profdata`): hot functions 18.33 to 15.01 MiB, slow functions 15.62 to 12.57 MiB.
  - PMU counters of the emulation thread for each second (20 s of the fight, `h10/rh_*.cnt`):

    | Program | Clocks | Instructions | L1I refills | L1D refills | L1D TLB refills | L2 refills |
    |---|---:|---:|---:|---:|---:|---:|
    | `vu/ps2run-p7` (K237, with the ring code of K242) | 1091 M | 629 M | 8.93 M | 2.84 M | 0.25 M | 3.27 M |
    | `vu/ps2run-p8` | 1058 M | 602 M | 8.20 M | 2.68 M | 0.09 M | 3.15 M |
    | `vu/ps2run-p8`, `PS2_RAM_HUGE=0` | 1067 M and 1087 M | 604 M and 623 M | 8.17 M | 2.84 M | 0.25 M | 3.17 M and 3.20 M |

  - Emulation thread for each frame (EE cycles 55545375724 in all runs):

    | Board | `vu/ps2run-p7` | `vu/ps2run-p8` | `vu/ps2run-p8`, `PS2_RAM_HUGE=0` |
    |---|---|---|---|
    | VU27 (`h10/rh.sh`, 2 runs each) | 33.98, 34.06 ms | 33.33, 33.48 ms | 33.49, 34.31 ms |
    | VU29 (`h10/v29.sh`, 3 runs each) | 33.98, 34.03, 34.03 ms | 33.83, 33.13, 33.12 ms | NOT RUN |

  - The map of the RAM asks for huge pages (`madvise`, the board has the THP mode `madvise`). `AnonHugePages` of the program is 32768 kB. The L1D TLB refills go from 0.25 M to 0.09 M each second. The gain in time is in the noise (2 runs).
  - Pictures: `sbp/gamel.sh p8a`, 8 of 8 pictures equal to `sbp/f_q17`, CORE_STATUS without a flag.
  - Tests: `make check` 19 PASS, 0 FAIL. ps2autotests with `--hot-split`: 54 PASS, 1 DIFF (known). These tests run without `PS2_RAM_HOST`. The board runs are the only test of the option.
  - Rule: do not put a test with a rare second branch in an inline function that hot code calls at many places. With PGO, write the test in a macro.
  - Rule: read the disassembly of one hot block after each change of the access macros. The size of the hot functions alone did not show the problem (15.41 MiB).
- **K239 Tile chain of the GS: three waits between the triangles of a chain removed (`CH_FAST`)** (2026-11-21, simulation, frame 10500 of the fight).
  - Study A3 (probes in the simulation): in a tile chain the raster unit works in 65.7 % of the clocks. The rest are serial waits between two triangles.
  - Part 1 (`gs_ttile`, `CP_EARLY`): the copy of the planes of the next triangle waited until all groups left the 32 stages of `gs_dda_eval`. The planes are used only in the stages 1 to 4. Now the copy loads when the last group left stage 4.
  - Part 2 (`gs_core`): the decision window had 7 clocks, because `p_ovl` needs them. A triangle of a chain does not use `p_ovl`. In a chain the window now has 4 clocks.
  - Part 4 (`gs_core`): the vertex pops stopped while a triangle waited in the setup pipe. Now the core takes the vertex writes of the next triangle in this time.
  - Generic `CH_FAST` (0 to 7, sum of 1, 2 and 4) in `gs_core`, `gs_top` and `gs_top_axi`. Build value `GS_CH_FAST`. It needs `GS_TT_CHAIN=1` and `GS_TT_PIPE=1`.
  - Simulation, frame 10500 (`gs_core_tb`, values of VU27): 6864158 to 6140852 clocks (−10.5 %). The memory file is equal to the file of the base run. The 5 counter errors of the testbench are also in the base run.
  - Random chain bench: 48 of 48 tests PASS with `CH_FAST=7`.
  - `CORE_SPR_GEN` of `Makefiles/recomp/Makefile` now has `-gCH_FAST=7`.
  - Board result: K241.
- **K240 VU1: the VF reads of the lower unit use the write-back bypass (`LBYP`)** (2026-11-21, simulation, 699 programs of the fight).
  - Study A3: a pair needs 1.362 clocks, 0.3585 of them are stall clocks. The largest part (0.0968) is a lower read of a VF that `vu_fmac` writes: the read waited for the register write (distance 6).
  - Fix (`vu_upper`, generic `LBYP`, needs `LEAN`): the read ports of the lower unit (`o_lr_s`, `o_lr_t`) use the bypass of the write-back, as the upper sources. `o_pend` is clear in the write-back clock.
  - `vu1_core` has the default `LBYP=false`. `vu1_port` has the default `LBYP=true` (not with `DUAL`).
  - Simulation (`vu1_core_tb`, record `fight.vec`, 1070155 pairs): 1457274 to 1409940 clocks to the program ends (−3.2 %). One error (program 392, K149) is in the two runs.
  - Board result: K241.
- **K241 Bitstream VU29 (VU27, `GS_CH_FAST=7` and `LBYP`): the frame goes from 38.10 ms to 36.27 ms** (2026-11-22, board, fork `2016604`).
  - Build: the values of VU27 and `GS_CH_FAST=7`. md5 `c7c63d42343ea65ac55f092e5700dfdc`, files in `firmware/build/zcu106/vu29`.
  - Route:

    | Value | VU27 | VU29 |
    |---|---:|---:|
    | LUTs | 166885 | 167462 |
    | WNS of the GS clock (endpoints) | −0.592 ns (3597) | −0.580 ns (5178) |
    | WNS of the VU clock (endpoints) | −0.312 ns (649) | −0.421 ns (859) |
    | WNS of `clk_pl_1` (endpoints) | +0.001 ns (0) | −0.293 ns (272) |

  - The timing is not met. VU29 is a measurement bitstream, as VU27.
  - Pictures (`sbp/gamel.sh v29a`, `vu/ps2run-p8`): 8 of 8 pictures equal to `sbp/f_q17`, EE cycles 55545375724, CORE_STATUS without a flag, 0 VU1 commands that the port does not know.
  - Fight, frames 9500 to 11200 (`h10/v29.sh`, 3 runs each, in turn):

    | Program | Frame | Emulation thread | Vector units | Render |
    |---|---|---|---|---|
    | `vu/ps2run-p8` | 36.28, 36.27, 36.26 ms | 33.83, 33.13, 33.12 ms | 21.89, 21.61, 22.06 ms | 22.53, 22.70, 22.68 ms |
    | `vu/ps2run-p7` | 36.34, 36.35, 36.35 ms | 33.98, 34.03, 34.03 ms | 22.14, 21.72, 21.69 ms | 22.43, 22.35, 22.40 ms |

  - VU27 with the same programs (K238): 38.10 to 38.11 ms. Thus VU29 gives −1.83 ms (−4.8 %).
  - The frame is 3.1 ms longer than the emulation thread of `vu/ps2run-p8`. The FPGA path is still the limit.
  - With VU29 the faster program gives a shorter frame (0.08 ms). With VU27 it gave no change.
- **K242 A small window for the GS rings does not help: the consumers are behind by megabytes** (2026-11-21, board VU27, experiment, not kept).
  - Idea: the producer writes the vu ring and the render ring in a window of 64 KiB to 1 MiB and wraps early, so that the data stays in the L2 cache.
  - Board (`h10/rw.sh`, `PS2_RING_WINDOW_KB` 0, 64, 256 and 1024): no change. Emulation thread 34.24 to 34.75 ms, L2 refills 3.27 M to 3.29 M each second.
  - Cause: the FPGA path is the limit. The consumer of the vu ring is 1.9 to 3.5 MiB behind the producer. The producer cannot wrap in the window, because the data in it is not read yet.
  - With 256 KiB the vu ring wrapped early about one time in each frame, the render ring 128 times in the run.
  - The code is not in the fork.
- **K243 VU1: the lean `vu_fmac` has a latency of 4 clocks, as the PS2 (`LAT4`)** (2026-11-22, simulation, 699 programs of the fight).
  - The game programs are scheduled for the latency 4 of the PS2. The lean `vu_fmac` had a latency of 5 clocks. Its multiplier has 2 stages (M1, M2) and its adder has 2 stages (A1, A2).
  - `LAT4` puts stage A1 in the clock of M2. A1 uses the control word `c(2)` and the product of this clock, not the registers after M2.
  - `vu_lat(fast, exact, lean, lat4)` of `vu_fmac.vhd` gives the latency. `vu_upper` uses it for the bypass and for `o_pend`.
  - Generic `LAT4` in `vu_fmac`, `vu_upper` and `vu1_core` (default false). It needs `LEAN` without `EXACT`.
  - Unit benches (nvc): `vu_fmac_tb` LEAN with `LAT4`, 20000 operations, 0 errors, also with `GAP_PCT=0`. `vu_upper_tb` with `host.txt`: 1927 results in 3052 clocks (3457 without `LAT4`), 0 errors.
  - Fight record (`vu1_core_tb`, 1070155 pairs, base with `LBYP`): 1409940 to 1330925 clocks to the program ends (−5.6 %). The one known error (program 392, K149) is in all runs.
  - Risk: the path of M2 and A1 in one clock. The route result is in K246: the VU clock has a WNS of −0.015 ns at 150 MHz.
- **K244 VU1: the divide unit makes 6 quotient bits in each clock and DIV writes Q in the last step (`QFAST`)** (2026-11-22, simulation).
  - Before: 2 bits in each clock for DIV, one clock for the result. Q was ready 9 clocks after the issue. The programs read Q about 7 pairs later.
  - `QFAST`: three radix-4 steps in each clock. Each step compares the rest with d, 2d and 3d (`d_den3` holds 3d). DIV writes Q in the clock of the last step. Q is ready 6 clocks after the issue.
  - RSQRT with `QFAST` uses 52 divide steps (one more step, the quotient bit 0 is not used), because the number of steps must be a multiple of 2.
  - Generic `QFAST` in `vu_lower` and `vu1_core` (default false).
  - Fight record: 1409940 to 1369220 clocks (−2.9 %) with `QFAST` alone. With `LAT4` and `QFAST`: 1256926 clocks (−10.9 %). The gain of the two options together is larger than the sum, because a shorter wait for Q is of no use while the operands come late.
  - More root bits in each clock (`ROOT_STEPS` 3 or 4) give no gain: 1256425 and 1256423 clocks. `ROOT_STEPS` stays 2.
  - Unit bench (nvc): `vu1_core_tb` with `seed2.txt` and `QFAST`: 1675 clocks (1687 without), 0 errors.
  - Build value `GS_VU_FAST` (0 to 3): 1 is `LAT4`, 2 is `QFAST`. `vu1_port` has the generic `VFAST`, `gs_top` and `gs_top_axi` have `VU_FAST`.
- **K245 CPU cache study: the L2 misses are about half of the emulation thread time, and no prefetch, code size or inline change gives a gain** (2026-11-22, board VU29 and VU30, experiments, not kept).
  - Question of the user: can the program run from the cache only? The A53 has 32 KiB L1 for instructions and 32 KiB L1 for data in each core. The 4 cores share 1 MiB L2.
  - Answer: no. The hot unit functions have 15.01 MiB, the slow twins 12.57 MiB, the guest RAM 32 MiB. The emulation thread loads about 117000 lines (7.3 MiB) from the memory in each frame. This is about 7 times the L2.
  - Cost benchmark on the board (scratch programs `l2bench` and `codepf`):

    | Case | Time |
    |---|---:|
    | Load of a line that is not in the L2 (random chain in 64 MiB) | 142.6 ns |
    | Load of a line that is in the L2 (random chain in 1 MiB) | 30.1 ns |
    | Call of a function in a code line that is not in the L2 | 182 ns |
    | The same call after `prfm pldl1keep` or `prfm pldl2keep`, 4 or more calls before | 63 to 75 ns |
    | The same call after `prfm plil1keep` or `prfm plil2keep` | 182 ns (no effect on the A53) |
    | `memcpy` of 64 MiB | 1802 MiB each second (29.75 M L2 refills each second) |
    | The same copy with `dc zva` for the destination | 943 MiB each second |

  - Estimate: the emulation thread has 3.2 M to 3.6 M L2 refills each second. With 143 ns for each refill, the L2 misses are 45 to 50 % of its time.
  - L2 refills of the emulation thread by area (`perfsamp`, event 0x17, `vu/ps2run-p8`, VU29): EE units 67.4 %, IOP 11.2 %, `memcpy` 8.1 %, `vif::transfer_words` 6.2 %, DMAC 1.8 %, VU0 1.6 %.
  - L2 refills in the EE units by guest block: 6190 blocks have refills, and 311 blocks have 50 % of them. About 44 % are code lines and about 51 % are data lines. There is no hot spot.
  - Cycle samples of the emulation thread (12 s at 4000 Hz, 46929 samples, `vu/ps2run-p8`, VU29):

    | Area | Share | Largest parts |
    |---|---:|---|
    | EE units | 59.4 % | 25 % of the unit cycles are in 22 guest blocks, 50 % in 158 blocks. The entry `switch` of the unit functions has 4.0 % of the unit cycles |
    | IOP | 13.6 % | Compiled blocks 5.4 %, `iop::execute` 2.7 %, `spu2::join` 2.5 %, `spu2::write` 0.8 %, `spu2::read` 0.8 % |
    | VIF1 | 8.9 % | `vif::transfer_words` 8.5 % (the dry decoder of K157) |
    | VU0 | 6.5 % | `vu::maddabc<false>` 3.6 %, `vu::maddbc<false>` 1.9 % |
    | libc | 4.1 % | `memcpy` |
    | GS queue | 2.7 % | `post_batch` 2.4 % |
    | DMAC | 1.7 % | |
    | Dispatch | 1.2 % | |

  - Counters of the same run for each second: 1146 M clocks, 644 M instructions, 95.8 M branches, 3.86 M branch misses, 8.81 M L1I refills, 2.90 M L1D refills, 3.44 M L2 refills.
  - Experiments (emulation thread time of the fight, `h10/ab.sh`, 3 runs in turn if no other number is given):

    | Experiment | Program | Result | Reference `vu/ps2run-p8` |
    |---|---|---|---|
    | Code prefetch in the hot units: `prfm pldl2keep` of the code 192 bytes ahead, each 4 statements (VU29) | `p9a`, hot units 16.39 MiB | 36.99, 37.09, 37.05 ms | 33.30, 33.13, 33.19 ms |
    | The same, 256 bytes ahead, each 8 statements (VU29) | `p9b`, 15.78 MiB | 35.83, 36.07, 35.73 ms | Same |
    | Optimization level `-Oz` (VU29, 1 run) | `p8oz`, hot units 8.88 MiB | 42.20 ms | 33.15 ms |
    | Optimization level `-Os` (VU29, 1 run) | `p8os`, 14.94 MiB | 33.71 ms | 33.15 ms |
    | Optimization level `-O2` (VU29, 1 run) | `p8o2`, 15.00 MiB | 33.15 ms | 33.15 ms |
    | Machine outliner at `-O3` (VU29) | `p8ol`, 10.68 MiB and 2.16 MiB of outlined code | 39.75, 39.79, 40.89 ms | 33.10, 33.15 ms |
    | Data prefetch 512 bytes ahead in the VIF1 dry decoder and in the DMA chain (VU30) | `p10` | 33.32, 33.31, 33.64 ms | 33.27, 33.29, 33.79 ms |
    | The same and a look-ahead to the next DMA tag and its data (VU30) | `p11` | 33.35, 33.33, 33.33 ms | 33.25, 33.27 ms |
    | MADD and MSUB families of the VU0 macro operations always inline (VU30) | `p12`, hot units 16.35 MiB | 33.26, 33.23, 33.27 ms | 33.59, 33.28 ms |

  - The frame was 33.96 ms in all runs with VU30. The EE cycles were equal in all runs (55545375724).
  - Counters of `p10`: the L2 refills of the emulation thread go from 3.56 M to 3.84 M each second, those of the copy thread from 1.23 M to 0.94 M. The prefetch only moves the refills between the threads.
  - `vif::transfer_words` has 8.5 % of the cycles and 6.2 % of the L2 refills. Thus the L2 refills are about 3 % of the thread time there. The copy thread reads the same lines at the same time (K217).
  - Added L2 traffic from a fifth thread (`l2bench stream` with a pace, VU30): emulation thread 33.28 ms without it, 36.27 ms with 2 M lines each second, 36.59 ms with 4 M, 37.07 ms with 8 M.
  - The step of 3 ms comes from the fifth thread itself, which uses a full core. The traffic adds about 0.13 ms for each 1 M lines each second. Thus less L2 traffic of the other threads gives little.
  - Result: no change in the fork. The compiler flags, the profile and the layout of K237 stay.
  - Rule: an explicit prefetch helps only if the address is known about 150 ns before the use, and if no other thread loads the line. The unit code has no such place.
  - Rule: smaller code is not faster here. Each form of smaller code (`-Oz`, the outliner) adds instructions, and the added instructions cost more than the saved refills.
  - Rule: a helper thread must not spin. A fifth thread that uses a full core costs 3 ms in each frame.
- **K246 Bitstream VU30 (VU29 with `LAT4` and `QFAST`): the frame goes from 36.27 ms to 33.96 ms, and the timing is better** (2026-11-22, board, fork `2016604`).
  - Build: the values of VU29 and `GS_VU_FAST=3`. md5 `993a57644cffc56e48fbea7ff55ace16`, files in `firmware/build/zcu106/vu30`.
  - Route:

    | Value | VU29 | VU30 |
    |---|---:|---:|
    | LUTs | 167462 | 166435 |
    | WNS of the GS clock (endpoints) | −0.580 ns (5178) | −0.215 ns (835) |
    | WNS of the VU clock (endpoints) | −0.421 ns (859) | −0.015 ns (2) |
    | WNS of `clk_pl_1` (endpoints) | −0.293 ns (272) | +0.061 ns (0) |

  - The timing is not met, but VU30 is the best bitstream of the VU line. `LAT4` removes one stage of registers in `vu_fmac`.
  - Pictures (`sbp/gamel.sh v30a`, `vu/ps2run-p8`): 8 of 8 pictures equal to `sbp/f_q17`, EE cycles 55545375724, CORE_STATUS without a flag, 0 VU1 commands that the port does not know. The counts of the VU1 programs (4561466) and of the pairs are equal to VU29.
  - Fight, frames 9500 to 11200 (`h10/v30.sh`, `vu/ps2run-p8`, 3 runs):

    | Run | Frame | Emulation thread | Vector units | Render |
    |---|---|---|---|---|
    | 1 | 33.97 ms | 33.25 ms | 21.64 ms | 22.37 ms |
    | 2 | 33.96 ms | 33.18 ms | 21.81 ms | 22.45 ms |
    | 3 | 33.96 ms | 33.28 ms | 21.70 ms | 22.38 ms |

  - VU29 with the same program (K241): 36.27 ms. Thus VU30 gives −2.31 ms (−6.4 %).
  - Board counters of the picture runs (last 40 seconds, `sbp/v29a.cnt` and `sbp/v30a.cnt`):

    | Value | VU29 | VU30 |
    |---|---:|---:|
    | Pairs each second | 110.2 M | 120.3 M |
    | VU1 programs each second | 53717 | 58617 |
    | VU1 active | 98.9 % | 98.0 % |
    | Pairs for each VU clock in a program | 0.759 | 0.841 |

  - The simulation gave 10.9 % fewer clocks for each pair (K244). The board has 10.8 % more pairs for each clock.
  - The frame is now 0.7 ms longer than the emulation thread. VU1 is active in 98 % of the time. Thus the emulation thread and VU1 are the limit together: a gain needs the two.
- **K247 The Cpu reference of a unit function does not escape (`PS2_NE`): the emulation thread is 1.0 ms faster** (2026-11-22, boards VU30 and VU31, fork `08e6725`, `vu/ps2run-p17`).
  - Measurement before (`vu/ps2run-p8`): a hot unit function loaded the guest registers from the Cpu again after each guest store. `unit_0016` had 2825 `ldr` instructions in 26208 instructions.
  - Cause: the compiler did not know that the Cpu reference stays in the function. Then a guest store (its address comes from an integer) can change the Cpu. Two conditions are necessary:
    1. Each function that a hot function calls with the Cpu or with a part of the Cpu has `[[clang::noescape]]` on that parameter. The macro `PS2_NE` (`runtime/include/ps2/attr.hpp`) gives the attribute. The declaration and the definition must have it. The inline operations (`fp2::ee`, `vu`, `mmi`) need it also: clang does not find it for a `linkonce_odr` function that it does not inline.
    2. The units have the flag `-mllvm -capture-tracking-max-uses-to-explore=1000000` (`firmware/recomp/cmake/aarch64-linux-gnu.cmake`). Clang follows only 100 users of a pointer. The Cpu of a unit function has thousands of users.
  - Without the flag the machine code was identical. With the attribute only on the runtime functions (`vu/ps2run-p13`), 14 of 118 units had no capture and the time did not change.
  - Fault found (`vu/ps2run-p14`, all functions with the attribute): 0 of 8 pictures equal, EE cycles 55545375686. The emulation thread was 1.0 ms faster, thus the gain was real and the code was wrong.
  - Cause of the fault: a VU0 macro group sets the FPCR to "round toward zero" between two `msr` instructions (inline asm without a pointer operand). The compiler had the float operands in registers and did the float operation before the first `msr`. Before the change, the reload of the operands from the Cpu after the asm kept the operation in the window.
  - Fix: `simd::add4` and `simd::mul4` (`runtime/include/ps2/vu.hpp`) tie their operands to a position after the `msr` with an empty asm (`"+w"` operands).
  - The live compile paths (`ee_live.cpp`, `vu_live.cpp`) embed the new header. Without it `tests/disc_boot.py` failed ("missing code at 0x00200000").
  - Tests of the fork: `make check` 19 PASS, 0 FAIL. ps2autotests on aarch64 with `PS2_EERECOMP_FLAGS=--hot-split`: 54 PASS, 1 DIFF (`vu/lower/efu`, the known DIFF). `make relink` and `make test`: PASS.
  - The generator writes the attribute into the unit signatures. The units of `eerecomp` at `08e6725` are identical to the units of `2016604` plus the attribute.
  - Code size of the 118 hot functions: 15.01 MiB to 14.68 MiB. `unit_0016`: 26208 to 25166 instructions, `ldr` 2825 to 1863.
  - Fight, frames 9500 to 11200, board VU30 (`h10/p13.sh p16`, runs in turn). Pictures 8 of 8 equal to `sbp/f_q17`, EE cycles 55545375724:

    | Program | Frame | Emulation thread |
    |---|---|---|
    | `vu/ps2run-p8` | 33.96, 33.96 ms | 33.36, 33.30 ms |
    | `vu/ps2run-p16` (the change) | 33.91, 33.92, 33.93 ms | 32.25, 32.39, 32.34 ms |

  - On VU30 the frame does not change, because VU1 is the limit. On VU31 the gain is in the frame (K248).
  - `vu/ps2run-p17` is the build of the fork commit with the flags of the toolchain file. On VU31: 8 of 8 pictures equal, EE cycles 55545375724, frame 33.07, 33.07 and 33.09 ms, emulation thread 32.27, 32.25 and 32.30 ms.
  - Rules:
    1. Put `PS2_NE` on each reference parameter of a new function that a unit function calls with the Cpu or a part of it. One function without it stops the effect in all its callers.
    2. A hot unit function must not call a function that changes the Cpu through the global object, if that function does not get the Cpu. The compiler does not see such a change. A count of the calls in 8 units found only `fp::cvt_s_w` and `sqrt` without a Cpu parameter.
    3. An inline asm without a pointer operand does not hold a value that the compiler has in a register. Tie each float operation to its FPCR window with operands of the asm.
  - Experiments of the same night, not kept:
    - Longer time slices of the EE (`PS2_MAX_SLICE`, default 20000 EE cycles): 60000 gave 32.13 ms and 200000 gave 32.50 ms for the emulation thread (one picture run each, default 32.40 ms). The EE cycles changed (55545375726 and 55545375872). No gain, the option is not in the fork.
    - Restart of a region of a hot function at its start (then the Cpu stores in the region can go): a count in `unit_0016` found only 0.6 % of the instructions. Not done.
- **K248 Bitstream VU31 (VU clock of 160 MHz): frame 33.08 ms with `vu/ps2run-p17`, the timing is not met** (2026-11-22, V-7 of `PLAN_PERFORMANCE.md` section 13.6).
  - Build: the values of VU30 and `GS_VU_MHZ=160`. md5 `41afb8690a17edfb0ce2140ef8fc5942`, files in `firmware/build/zcu106/vu31`.
  - Route:

    | Value | VU30 | VU31 |
    |---|---:|---:|
    | LUTs | 166435 | 166347 |
    | WNS of the GS clock (endpoints) | −0.215 ns (835) | −0.656 ns (5497) |
    | WNS of the VU clock (endpoints) | −0.015 ns (2) | −0.902 ns (1685) |
    | WNS of `clk_pl_1` (endpoints) | +0.061 ns (0) | −0.079 ns (22) |

  - CAUTION: Use VU31 only as a measurement bitstream. The VU clock has a violation of 14 % of its period. The bitstream passed all runs of this night on one board at room temperature. This does not prove the function on another board or at another temperature. VU30 is the bitstream with the smaller violation.
  - The worst path of the VU clock goes from a VI register of the lower unit (`u_lw/vi_reg`) to the wait list of the upper unit (`u_up/pend_reg`). This is the issue rule of a pair.
  - Pictures (`h10/v31.sh`, `vu/ps2run-p16`): 8 of 8 pictures equal to `sbp/f_q17`, EE cycles 55545375724, CORE_STATUS without a flag, 0 VU1 commands that the port does not know, 4561466 VU1 programs.
  - Fight, frames 9500 to 11200:

    | Board | Program | Frame | Emulation thread |
    |---|---|---|---|
    | VU30 | `vu/ps2run-p8` | 33.96, 33.96, 33.97 ms | 33.29, 33.28, 33.27 ms |
    | VU31 | `vu/ps2run-p8` | 33.52, 33.48, 33.56 ms | 33.22, 33.16, 33.28 ms |
    | VU31 | `vu/ps2run-p16` | 33.09, 33.08, 33.08 ms | 32.31, 32.31, 32.31 ms |
    | VU31 | `vu/ps2run-p17` | 33.07, 33.07, 33.09 ms | 32.27, 32.25, 32.30 ms |

  - VU31 alone gives −0.44 ms: then the emulation thread is the limit (frame 0.3 ms above it). The change of K247 gives −0.43 ms more. The two together: 33.96 ms to 33.08 ms (−2.6 %).
  - Board counters of the picture runs (last 40 seconds, `sbp/v30a.cnt` and `sbp/v31a.cnt`). The counters count clocks of the GS clock (200 MHz):

    | Value | VU30 | VU31 |
    |---|---:|---:|
    | Pairs each second | 120.3 M | 126.0 M |
    | VU1 programs each second | 58617 | 61449 |
    | VU1 active | 98.0 % | 97.9 % |
    | Pairs for each VU clock in a program | 0.841 | 0.829 |

  - The VU clock is 6.7 % faster, the pairs each second are 4.7 % more. The waits for the memory and for the host port have a constant time, thus the pairs for each clock decrease.
  - The frame is 0.8 ms longer than the emulation thread and VU1 is active in 98 % of the time. Thus VU1 is the limit again, and the emulation thread follows 0.8 ms behind.
- **K249 VU1: a lower word that reads the flags waits fewer clocks (`FLFAST`): −3.4 % of the VU clocks** (2026-11-22, simulation, 699 programs of the fight).
  - Count before (fight record, 1070155 pairs, `LAT4` and `QFAST`): 21364 lower words read the flags. They wait 69027 clocks, thus 3.2 clocks for each word.
  - Cause: the flags of a pair are valid 4 cycles after the pair. `vu_flags` puts each pair into a queue of events and writes the flag rings one event later. A read word waits until the rings hold all events that it can see.
  - `FLFAST` (generic `FAST` of `vu_flags`) has four parts:

    | Part | Change |
    |---:|---|
    | 1 | The register `t_p1` holds the cycle of a pair with the step 1 before the pair comes to the input. The lookup is valid one clock after the pair came, not two |
    | 2 | An event with upper flags uses the MAC of the write-back in the clock of the write-back, if no older MAC waits. Before, the MAC went through a FIFO first (one clock) |
    | 3 | If the first event executes and each later event is too new for the pair, the values of the event go to the output registers in the same clock. Not for an event with FSSET or FCSET |
    | 4 | A pair without upper flags, CLIP, FSSET and FCSET makes no event |

  - Part 3 is correct because these values are the values that the lookup of the next clock finds: the newest entries of the rings.
  - Result: the flag words wait 27284 clocks. 18404 words wait 1 clock and 2960 words wait 3 clocks. The fight record needs 1213784 clocks (before 1256926, −3.43 %).
  - Evidence: the fight record has only the known error of program 392 (K149). The random programs `seed1.txt` to `seed6.txt` (250 programs each for seed3 to seed6) have 0 errors.
  - `make sim`: `vu1_core_tb` has two configurations with `-gFLFAST=true`. `vu1_port_tb` has one with `-gVFAST=7`.
  - Build value `GS_VU_FAST`: 4 is `FLFAST`. The value is a sum, thus 7 is `LAT4`, `QFAST` and `FLFAST`.
  - Not done: a flag word with 0 wait clocks. It needs a path from the flag rings into `go`, and `go` is on the worst path of the VU clock (K248).
- **K250 One range guard for a group of accesses (`eerecomp --guard-groups`, H17): the emulation thread is 0.35 ms faster** (2026-11-22, board VU31, fork `a3bcf26`, `vu/ps2run-p18`).
  - Measurement before: each access of a hot unit function has its own guard (compare and branch, K237). GoW2 has 170443 guards in 118 hot functions.
  - A group is a straight sequence of accesses with the same base register and constant offsets. The sequence has no label, no branch, no call with the Cpu and no write of the base register.
  - The first access of a group checks the range of all members (`PS2_HOT_G`, `PS2_HOT_ST_G` in `runtime/include/ps2/memory.hpp`). The other members have no guard (`PS2_HOT_N`, `PS2_HOT_ST_N`).
  - On a miss the hot function leaves at the first access of the group to the slow function. This is always correct: no member of the group ran in the hot function.
  - The range test accepts a group that is fully in the RAM or fully in the scratchpad. A group that crosses a limit goes to the slow function.
  - GoW2: 65362 of 170443 accesses (38.3 %) have no own guard. Code size of the 118 hot functions: 14.68 MiB to 13.42 MiB. `unit_0016`: 25166 to 22341 instructions.
  - PGO: the macros of a group keep the statement structure of `PS2_HOT_MISS`. Thus the function hash of clang does not change (`-Wprofile-instr-out-of-date` gives no warning) and the profile `gow2-fight-v8.profdata` stays valid.
  - Tests of the fork: `tests/codegen_hot_split.py` with a part for the groups (PASS). `make check`: 19 PASS, 0 FAIL. ps2autotests on aarch64 with `PS2_EERECOMP_FLAGS="--hot-split --guard-groups"`: 54 PASS, 1 DIFF (`vu/lower/efu`, the known DIFF).
  - The units of `eerecomp` at `a3bcf26` are identical to the units of the measured program (`cmp` of 118 files).
  - Fight, frames 9500 to 11200, board VU31 (`h10/pab.sh p18 vu/ps2run-p18 vu/ps2run-p17`, runs in turn). Pictures 8 of 8 equal to `sbp/f_q17`, EE cycles 55545375724:

    | Program | Frame | Emulation thread |
    |---|---|---|
    | `vu/ps2run-p17` | 33.06, 33.07, 33.08 ms | 32.24, 32.28, 32.29 ms |
    | `vu/ps2run-p18` (the change) | 32.99, 32.98, 32.98 ms | 31.89, 31.91, 31.94 ms |

  - The emulation thread gains 0.35 ms (1.1 %). The frame gains 0.09 ms, because VU1 is the limit (K248).
  - The count before the change gave 2.8 % of the thread time. The measured gain is smaller: a guard that the branch unit predicts costs less than its part of the instructions.
  - Not done: a group that continues after a conditional branch (count: 42.3 % in place of 38.3 % of the guards).
- **K251 VU1: the EFU does 3 digit steps in each clock (`EITER = 3`): −2.3 % of the VU clocks** (2026-11-22, simulation).
  - Count before (with `FLFAST`): a lower word waits 33596 clocks for the EFU (WAITP and the next EFU word). The fight record has 1314 starts of ERLENG. One ERLENG needs 74 clocks.
  - Cause: the root and the reciprocal of `vu_efu` made one digit in each clock (26 clocks each). Each step of the EFU program needed 3 clocks.
  - Generic `ITER` of `vu_efu` (`EITER` in `vu_lower` and `vu1_core`). The root and the reciprocal do `ITER` digit steps in each clock. With `ITER = 3` each needs 9 clocks.
  - With `ITER > 1` a step of the EFU program needs 2 clocks. The operands of the next step load in the clock that writes the result, with a bypass for this result.
  - The results do not change: the unit does the same digit steps in the same order. ERLENG needs 35 clocks.
  - Result: the wait for the EFU is 8393 clocks. The fight record needs 1186050 clocks (before 1213784, −2.28 %).
  - Evidence: `vu_efu_tb` with `ITER` 1 to 4: 2000 words each, 0 errors. The negative control fails as required. `make sim` has two configurations with `-gITER=3`.
  - Build value `GS_VU_FAST`: 8 is `EITER = 3`.
  - Not kept: 4 root steps of the divide unit in each clock (`ROOT_STEPS = 4`) give only −0.26 % more (1146986 clocks with all options). The gain is too small for the risk on the timing.
- **K252 VU1: after ILW and ILWR the next pair waits only if it uses the VI register of the load (`LDFAST`): −2.0 % of the VU clocks** (2026-11-22, simulation).
  - Count before: the block of one clock after each ILW and ILWR costs 24865 clocks.
  - Cause: the VI register of a load is written one clock after the issue. The block stopped each next pair, with or without a use of this register.
  - `LDFAST` (generic of `vu_lower` and `vu1_core`): the next pair issues in the clock of the VI write if no register field of its lower word is the register of the load.
  - The fields are `it`, `is` and `id` of the lower word. FCEQ, FCAND and FCOR write VI1 without a field, thus they wait after a load to VI1. A load to register 0 always waits.
  - The test uses the three fields of each lower word, also if the word does not use a field as a register. Thus some pairs wait without a need. This is always correct.
  - Result: the block costs 921 clocks. The fight record needs 1162106 clocks (before 1186050, −2.02 %).
  - Build value `GS_VU_FAST`: 16 is `LDFAST`.
- **K253 VU1: a word waits only for a pending write of a VF lane that it reads (`LHAZ`): −1.0 % of the VU clocks** (2026-11-22, simulation).
  - Before: a read of a VF register waited for each pending write of `vu_fmac` to this register. But many words write or read only some of the lanes x, y, z and w.
  - `LHAZ` (generic of `vu_upper`, `vu_lower` and `vu1_core`, needs `LEAN`): `vu_upper` holds the destination lanes of each stage (`o_pend_l`, 4 bits for each register).
  - An upper word waits only if a stage writes a lane that the word reads. The read lanes are the destination lanes, and the broadcast lane for the second operand. CLIP reads x, y, z of the first operand and w of the second.
  - A lower word waits only if a pending lane is a lane that it reads or writes.
  - Why it is correct: the write-back changes only the lanes of the destination. Thus a lane without a pending write has its last value in the register file.
  - Result: the fight record needs 1149974 clocks (before 1162106, −1.04 %).
  - Evidence: fight record (only the known error of K149), `vu1_port_tb` with `-gVFAST=63` (2 configurations). The random programs of `vu1_core_tb` use the exact `vu_fmac` (not `LEAN`), thus they do not test `LHAZ` in `vu_upper`.
  - Build value `GS_VU_FAST`: 32 is `LHAZ`. The range is 0 to 63.
  - The four options together (K249, K251 to K253), fight record with `LAT4` and `QFAST`:

    | Options | Clocks to the program ends | Step |
    |---|---:|---:|
    | `LAT4`, `QFAST` (VU31) | 1256926 | |
    | and `FLFAST` (VU32) | 1213784 | −3.43 % |
    | and `EITER = 3` | 1186050 | −2.28 % |
    | and `LDFAST` | 1162106 | −2.02 % |
    | and `LHAZ` (VU33) | 1149974 | −1.04 % |

    Sum: −8.51 %. A pair needs 1.075 clocks (before 1.175).
  - Stall clocks that stay (all options): flag words 27284, lower hazards 18963, upper operands 18735, EFU 8393, others 4347.
- **K254 Bitstream VU32 (VU31 with `FLFAST`): frame 32.93 ms. The GS takes most of the gain of VU1** (2026-11-22, board, `vu/ps2run-p18`).
  - Build: the values of VU31 with `GS_VU_FAST=7`. The build used the tree before the options of K251 to K253. These options are off at the value 7. md5 of `zcu106_hdmi_gs.bit.bin`: `6e3387c028678ba7007d64c40fb27183`. The files are in `firmware/build/zcu106/vu32/`.
  - Route: 167434 LUTs (VU31: 166347). The timing is not met:

    | Clock | VU31 | VU32 |
    |---|---:|---:|
    | GS clock, 200 MHz (WNS) | −0.656 ns | −0.908 ns |
    | VU clock, 160 MHz (WNS) | −0.902 ns | −0.281 ns |
    | `clk_pl_1` (WNS) | −0.079 ns | +0.034 ns |

  - Fight, frames 9500 to 11200 (`h10/pab.sh v32 vu/ps2run-p18`). Pictures 8 of 8 equal to `sbp/f_q17`, EE cycles 55545375724, `CORE_STATUS` without flags:

    | Bitstream | Frame | Emulation thread |
    |---|---|---|
    | VU31 (K250) | 32.99, 32.98, 32.98 ms | 31.89, 31.91, 31.94 ms |
    | VU32 | 32.93, 32.93, 32.93 ms | 31.84, 31.87, 31.85 ms |

  - Board counters of the picture runs (last 40 seconds, `sbp/p18a.cnt` and `sbp/v32a.cnt`, shares of the GS clocks):

    | Value | VU31 | VU32 |
    |---|---:|---:|
    | Pairs each second | 126.4 M | 127.2 M |
    | Pairs for each VU clock in a program | 0.829 | 0.845 |
    | VU1_RUN (program in work) | 95.3 % | 94.1 % |
    | VU1_XSTALL (VU1 waits for the GS at XGKICK) | 1.6 % | 3.7 % |
    | VU1_STARVE (waits for the ring) | 2.3 % | 2.2 % |
    | GS busy | 95.5 % | 96.3 % |

  - VU1 does 1.9 % more pairs in each VU clock (simulation: 3.5 %, the waits for the memory and for the host port stay). But the frame gains only 0.05 ms.
  - Cause: VU1 now waits for the GS in 3.7 % of the time (before 1.6 %). The GS is busy in 96.3 % of the clocks. Thus the GS takes most of the time that VU1 gains.
  - Queue statistics (`PS2_QUEUE_STATS=1`, run `qs32`, frame 32.92 ms): the emulation thread never waits for a full ring (0 producer stalls on the two rings). The consumer of the VU ring sleeps 30 % to 60 % of the time, the consumer of the render ring about 18 %.
  - The three units are near one another again: emulation thread 31.85 ms of 32.93 ms (96.7 %), VU1 with its waits for the GS 97.5 %, GS 96.3 %.
  - Rule: a gain for the frame now needs the GS, VU1 and the emulation thread together. A faster VU1 alone only moves the wait to XGKICK.
  - Not kept: `PS2_VIF_COPY_MIN` (pieces of 128 or 32 bytes to the copy thread, experiment on VU31): emulation thread 31.90 ms with 512, 128 and 32 bytes.
- **K255 Sound chip: the render makes runs of samples (H18): the emulation thread is 0.37 ms faster** (2026-11-22, board, bitstream VU32, fork `506af17`).
  - Before: the SPU2 render did each sample alone, with the block decode check, the reverb pointer and the modulo in each step.
  - Change (fork, 4 commits):
    1. `27d4e2b`: test `ps2spu2test`. It compares the render with a copy of the render before the change (random register writes and random sample data).
    2. `5de71ed`: the render does all samples between two ADPCM block borders in one loop.
    3. `f224cad`: the ADPCM decode of a block has a shorter chain of operations.
    4. `506af17`: the reverb offsets get the modulo of the ring size one time for each batch.
  - Test on the PC: `ps2spu2test 20000 6`: 120000 ticks, 0 failed. `PLATFORM=zcu106 FLOW=recomp make check` runs `ps2spu2test 5000 4` on aarch64 with QEMU.
  - Board (fight, `h10/pab.sh s19 vu/ps2run-p19 vu/ps2run-p18`, 3 runs in turn):

    | Program | Frame | Emulation thread |
    |---|---|---|
    | `vu/ps2run-p18` (fork `a3bcf26`) | 32.91, 32.94, 32.93 ms | 31.82, 31.87, 31.87 ms |
    | `vu/ps2run-p19` (fork `506af17`) | 32.80, 32.82, 32.81 ms | 31.45, 31.53, 31.48 ms |

  - The 8 pictures are equal to the reference. The EE cycles are equal (55545375724).
  - The sound is equal: the two programs write the same sound file with `PS2_DUMP_AUDIO` (7680044 bytes, md5 `062435046641bb6d42b2420dc9e53ce3`, `h10/aud.sh`).
  - The frame gains 0.11 ms. The emulation thread gains 0.37 ms, because it waits less for the SPU2 worker (K236).
- **K256 GS: `gs_tile` copies the texels of a SPRITE that has one texel for each pixel (`TCOPY`): 933 clocks in place of about 5180 for a channel shuffle sprite** (2026-11-22, simulation).
  - Fact from the fight frame 10500 (694313 quadwords): the game draws 160 sprites of 8 x 896 pixels in 5 groups of 32 (1.15 M pixels).
    - All have a PSMCT16 frame with FBMSK 0x00003FFF, a 16-bit texture, the nearest filter, TFX = DECAL and no blend.
    - The texture is the frame itself with a shift of 8 pixels, a second buffer, or the Z buffer as PSMZ16.
    - In PSMCT16 the pixels x and x + 8 are the two halves of one word. Thus a sprite moves colour bits from one half of a word to the other half (channel shuffle).
    - The texture path does these sprites with one texel fetch for each pixel: 0.72 clocks for each pixel, about 0.83 M clocks of about 6.1 M GS clocks of the frame.
  - Change: generic `TCOPY` of `gs_core` and `gs_tile` (build variable `GS_TCOPY`). `gs_tile` runs in its rectangle mode. Its second address unit (the unit of the Z tile) gives the address of the source tile in the texture.
    - A tile has 4 x 2 pixels in 8 words. All formats have the same order of these pixels. Thus the 8 texels of a tile are the 8 words of one tile of the texture if the texel shift is a multiple of 4 on X and of 2 on Y.
    - The unit makes the 8 colours from the source tile (16-bit texel with the rules of TEXA, 24-bit and 32-bit texel directly) and gives them to its 8 pixel units. The pixel units do the tests, the blend and FBMSK as for each other tile.
    - Reads for each tile: the source tile and the frame tile. One read if the source tile is the frame tile.
    - No frame read if FBMSK is the only cause of the read and each byte of the mask is 0x00 or 0xFF: the byte enables protect the bytes.
  - Conditions (all in `gs_core`, else the sprite uses the texture path as before):

    | Item | Condition |
    |---|---|
    | Primitive | SPRITE with FST, WMS and WMT are REPEAT or CLAMP, no overlap mode |
    | Texture | PSMCT32, PSMCT24, PSMCT16, PSMCT16S or the Z format with the same bits (no CLUT) |
    | Frame | PSMCT32, PSMCT24, PSMCT16 or PSMCT16S |
    | Texture function | TFX = DECAL, or TFX = MODULATE with the colour 0x80 (and the alpha 0x80 if TCC = 1) |
    | Scale | U − X and V − Y are equal at the two vertices (one texel for each pixel) |
    | Shift | floor((U − X) / 16) is a multiple of 4, floor((V − Y) / 16) is a multiple of 2 |
    | Filter | Nearest, or bilinear with the fractions of U − X and V − Y equal to 8/16 (the pixel is at the centre of a texel, the other weights are 0) |
    | Range | All texels are in the texture (no wrap) |
    | Z | No Z read and no Z write |

  - The texel colours go into a register when the source tile comes from the memory. Thus the path into the pixel units starts at a register, as for a tile of `gs_ttile`.
  - Simulation (`gs_core_tb`, CPU GS of the fork as the reference):
    - New cases of `core_random` (FEATURES bit 16, value 65536): 70 sprites near the pattern, with random formats, shift, filter, TFX, FBMSK, TEST, ALPHA, TEXA, TCC and FBA. Some cases break one condition.
    - 40 runs (FEATURES 65536 and 65567, seeds 1 to 5, frame formats 00, 01, 02 and 0A, `MEM_READY=1`): 40 PASS, picture and memory equal to the CPU GS.
    - A count in 3 runs: 20 to 32 sprites of a run use the copy mode, with each texture format and with DECAL and MODULATE.
  - Fight frame 10500 (`gs/f1.stim`, `MEM_READY=0`, the memory of the two runs is equal after the full frame):

    | Part | Without `TCOPY` | With `TCOPY` |
    |---|---:|---:|
    | Full frame (with the memory image of 4 MiB at the start, about 1.05 M clocks) | 7017375 clocks | 6183015 clocks |
    | Window 67.80 % to 69.20 % (4 of the 5 shuffle groups) | 1210312 clocks | 666688 clocks |
    | Window 37.70 % to 38.60 % (bilinear copy of the frame, 16 sprites of 32 x 448) | 440237 clocks | 281213 clocks |
    | One shuffle sprite (896 tiles) | about 5180 clocks | 933 clocks |

  - The frame without the memory image needs 14.0 % fewer clocks (5.97 M to 5.13 M).
  - Not in the copy mode: the pass with a PSMT8H texture (CLUT) at 96.84 % of the frame, and the passes with a scale that is not 1.
  - Study of the overlap rule in the same run: textured primitives with the rule need 486201 clocks (7.9 %). 16 sprites of 32 x 256 pixels need 265987 of them (2.03 clocks for each pixel): a bilinear blur that reads its own buffer with a shift of half a texel (TBP0 0x1300 = 32 x FBP 0x98). Each pixel needs the result of the pixel before. This is a candidate (a path that does this recursion in one clock for each pixel).
- **K257 Bitstream VU33 (`GS_VU_FAST=63`): VU1 is 5 % faster in a program, but the frame does not change. The GS is the limit again** (2026-11-22, board, `vu/ps2run-p19`).
  - VU33 is VU32 with `EITER = 3`, `LDFAST` and `LHAZ` (K251 to K253). md5 `dd2353905d81f11bfe158d79503623c2`, files in `firmware/build/zcu106/vu33/`.
  - Route: the timing is not met.

    | Value | VU32 | VU33 |
    |---|---:|---:|
    | WNS of the GS clock (200 MHz) | −0.908 ns | −0.534 ns |
    | WNS of the VU clock (160 MHz) | −0.281 ns | −0.464 ns |
    | Endpoints with a violation | 3736 | 2603 |
    | CLB LUTs | 167434 | 169009 (73.35 %) |

  - Board (`h10/p1.sh v33 vu/ps2run-p19`): the 8 pictures are equal to the reference, the EE cycles are equal (55545375724).

    | Bitstream | Frame (3 runs) | Emulation thread |
    |---|---|---|
    | VU32 (K255) | 32.80, 32.82, 32.81 ms | 31.45, 31.53, 31.48 ms |
    | VU33 | 32.77, 32.80, 32.79 ms | 31.44, 31.40, 31.44 ms |

  - Board counters of the picture runs (last 40 seconds, `sbp/v32a.cnt` and `sbp/v33a.cnt`, shares of the GS clocks):

    | Value | VU32 | VU33 |
    |---|---:|---:|
    | Pairs for each VU clock in a program, without the wait at XGKICK | 0.879 | 0.926 |
    | VU1_RUN (program in work) | 94.1 % | 92.8 % |
    | VU1_XSTALL (VU1 waits for the GS at XGKICK) | 3.7 % | 9.0 % |
    | VU1_STARVE (waits for the ring) | 2.2 % | 1.9 % |
    | GS busy | 96.3 % | 97.3 % |

  - VU1 does 5.3 % more pairs in each clock in which it does not wait for the GS (simulation: 8.5 % fewer clocks).
  - The frame gains 0.02 ms. This is less than the noise of 0.05 ms.
  - Cause: VU1 now waits for the GS in 9.0 % of the time. The GS is busy in 97.3 % of the clocks.
  - Rule: the next gain must come from the GS (K256), then from the emulation thread (31.4 ms of 32.8 ms).

- **K258 IOP on its own thread (`PS2_IOP_THREAD=1`, H20): the emulation thread is 1.95 ms faster, but the game result changes** (2026-11-22, board VU33, fork branch `h20-iop-thread`, program `vu/ps2run-p20`).
  - Design (fork `runtime/src/iop/thread.cpp`): the IOP side (interpreter, compiled blocks, IOP kernel, SPU2 tick, devices) runs one EE time slice behind the EE on the thread `ps2-iop`.
    - At each border of a time slice the EE waits for the IOP job of the slice before, then it starts the next job.
    - Each EE access to an IOP state waits for the job first. IOP writes to the EE memory go into a list that the EE applies at the wait.
    - Thus the result is the same in each run. With the variable not set, the code paths and the result do not change.
  - PC (x86-64): the unit tests, `disc_boot.py` and `test_memcard.py` PASS with the mode off and on. In the fight from frame 10499 to 11030 the pictures and the sound are equal to the mode off. From frame 0 (boot), 38 of 40 pictures differ a little (an animation that moved in time).
  - Board (`h10/iop.sh i20 vu/ps2run-p20`, 2 runs of each configuration, frames 9500 to 11200):

    | Configuration | Frame | Emulation thread | EE cycles |
    |---|---|---|---|
    | Mode off | 32.77, 32.78 ms | 31.38, 31.41 ms | 55545375724 |
    | `PS2_IOP_THREAD=1` | 32.41, 32.44 ms | 30.60, 30.44 ms | 55545375774 |
    | With `PS2_IOP_SPIN_US=200` | 32.47, 32.44 ms | 30.49, 30.44 ms | 55545375774 |
    | With `PS2_IOP_SPIN_US=0` | 32.41, 32.48 ms | 30.71, 30.76 ms | 55545375774 |
    | With `PS2_IOP_JOB_CYCLES=60000` | 32.46, 32.44 ms | 29.89, 29.92 ms | 55545375696 |
    | With `PS2_SPU2_THREAD=0` (the SPU2 render on the IOP thread) | 32.39, 32.40 ms | 29.44, 29.46 ms | 55545375774 |

  - Board, VU34 (K260), program `vu/ps2run-p24` (fork `c43fa29`, units of `vu/ps2run-p21`), `h10/iop2.sh i24 vu/ps2run-p24`, 3 runs of each configuration:

    | Configuration | Frame | Emulation thread | EE cycles |
    |---|---|---|---|
    | Mode off | 31.15, 31.11, 31.20 ms | 31.14, 31.09, 31.19 ms | 55545375724 |
    | `PS2_IOP_THREAD=1` | 29.97, 29.87, 29.93 ms | 29.87, 29.79, 29.85 ms | 55545375774 |
    | With `PS2_SPU2_THREAD=0` | 29.51, 29.51, 29.61 ms | 29.38, 29.39, 29.39 ms | 55545375774 |

  - With VU34 the frame follows the emulation thread: the mode gives −1.23 ms (−1.61 ms with the SPU2 render on the IOP thread).
  - The picture run with the mode off (`sbp/f_i24a`) is equal to `sbp/f_q17` (8 of 8). The picture run with the mode on (`sbp/f_i24b`) is equal to the picture run with the mode on of VU33 (`sbp/f_i20a`, 8 of 8). Thus the result of the mode is the same on two bitstreams and in each run. `sbp/f_i24b` is a candidate reference for the mode.
  - The EE waits at the borders for the IOP thread: 4.2 to 7.2 s in a run (the IOP thread needs 16 to 48 s of CPU time).
  - The frame gains only 0.38 ms, because the GS is the limit (K257).
  - The pictures of the picture run (`sbp/gamel.sh i20a`) differ from `sbp/f_q17`: 1.6 % of the pixels at frame 9000, 94 % at frame 10500 (mean difference 9.6 of 255). The run starts from the state of frame 8900. Thus the game takes a different path when the IOP answers come later.
  - PC check (x86-64, CPU GS, the same state, the same button presses, the x86 build of the branch): the pictures of the mode off and on differ in the same way (1.6 % of the pixels at frame 9000, 8.7 %, 27.4 %, 44.8 %, 65.2 %, 94.2 %, 94.8 %, 96.1 % at frame 11100). The EE cycles are the same as on the board (55545375724 and 55545375774). Thus the board and the PC take the same new path. The cause is the mode, not the FPGA.
  - Result: the mode is correct for the rules of the EE and the IOP, but it is not equal to the reference. The reference pictures of the fight are not usable with it. The mode stays off by default. Decision of the user (2026-11-22): do not use the mode, because the pictures change. The code stays in the fork main.
- **K259 The budget of a hot unit function in a local variable (`eerecomp --local-budget`, H21): the emulation thread is 0.16 ms faster** (2026-11-22, board VU33, option in fork `c43fa29`).
  - The measured program `vu/ps2run-p21` has the runtime of fork `506af17` and units from `eerecomp` of the study branch (the same change as `c43fa29`).
  - Study of the hot code (10 hottest unit functions, 27.5 % of the samples of the emulation thread, PC samples of `vu/ps2run-p18`):

    | Class of host instructions | Share of the samples |
    |---|---:|
    | VU0 macro operations inline | 30.3 % |
    | Guest integer work | 12.2 % |
    | FPU operations inline | 8.7 % |
    | Guest memory: data, address add, guards, other | 21.9 % |
    | Guest registers: loads and stores of the Cpu structure | 13.6 % |
    | Budget (`c.budget`) load and store | 5.1 % |
    | Branches, dispatch, calls, stack | 6.2 % |
    | Sign extension | 2.0 % |

  - Estimate: 4.9 host instructions for each guest instruction. 52 % of the stores of guest registers are dead on the hot path (no load before the next store).
  - Change: with `--local-budget` (needs `--hot-split`) the hot function keeps the budget in a local variable. It writes the budget back at each return, at the slow exit and around each call that can read it.
    - Without the option the units are byte-identical.
    - The PGO profile stays valid (no warning, the same 728 annotations).
  - Static effect: the hot functions go from 13.42 MiB to 11.59 MiB. Most of this is not the budget: the new control flow changes the frequency estimate of clang, and more VU0 and FPU operations are not inline.
  - Board (`h10/pab.sh b21 vu/ps2run-p21 vu/ps2run-p19`, 3 runs in turn, units `--hot-split --guard-groups --local-budget`):

    | Program | Frame | Emulation thread |
    |---|---|---|
    | `vu/ps2run-p19` | 32.78, 32.78, 32.79 ms | 31.38, 31.40, 31.45 ms |
    | `vu/ps2run-p21` | 32.74, 32.73, 32.73 ms | 31.28, 31.23, 31.25 ms |

  - 8 of 8 pictures equal to `sbp/f_q17`, EE cycles equal (55545375724).
  - Rule: a change of the control flow in the generated code can move the PGO inline decisions of clang. Measure each such change on the board, not only the instruction count.
  - Open candidates of the study: dead stores of guest registers (≤ 3.6 % of the host instructions, Estimate), a group guard in 64 bits with the base register and an offset for each member (1.4 %, Estimate).
- **K260 Bitstream VU34 (VU33 with `GS_TCOPY=1`): frame 32.73 ms to 31.09 ms, the emulation thread is the limit now** (2026-11-22, route and board, program `vu/ps2run-p21`).
  - Route (`firmware/build/zcu106/vu34`, md5 `4d76acdad92fa3c21866447da5ed547f`):

    | Item | VU33 | VU34 |
    |---|---:|---:|
    | CLB LUTs | 169009 | 170253 (73.89 %) |
    | WNS GS clock | −0.534 ns | −0.711 ns (2116 endpoints) |
    | WNS VU clock | −0.464 ns | −0.295 ns (398 endpoints) |

  - The worst path of the GS clock goes from `res_rd` of `gs_core` to `sb_poi` of `gs_ttile`. It is not in the logic of the copy mode. The timing is not met: VU34 is a measurement bitstream as VU31 to VU33.
  - Board (`h10/p1.sh v34 vu/ps2run-p21`, fight, frames 9500 to 11200):

    | Item | VU33 | VU34 |
    |---|---:|---:|
    | Frame (3 runs) | 32.73, 32.73, 32.74 ms | 31.09, 31.09, 31.08 ms |
    | Emulation thread | 31.23 to 31.28 ms | 31.07 to 31.08 ms |
    | Render thread | 21.8 ms | 19.4 ms |
    | GS busy (last 40 s of the picture run) | 97.3 % | 87.8 % |
    | VU1 waits for the GS at XGKICK | 9.0 % | 0.2 % |
    | VU1 runs a program | 92.8 % | 87.8 % |

  - 8 of 8 pictures equal to `sbp/f_q17`, EE cycles equal (55545375724).
  - GS busy clocks for each frame: 0.973 x 32.73 ms = 31.85 ms (VU33) and 0.878 x 31.09 ms = 27.30 ms (VU34), −14 %. This agrees with the simulation of K256 (−14 % of the drawing clocks of frame 10500).
  - Result: the frame is equal to the time of the emulation thread. The GS and VU1 have about 12 % free time. The next gain must come from the CPU side (EE units, VIF1 dry decoder, IOP).
- **K261 The hot VU0 and FPU operations always inline (`eerecomp --hot-inline`, H22): the emulation thread is 0.31 ms faster** (2026-11-22, board VU34, fork `71a7e17`).
  - Cause (K259): a change of the control flow moves the PGO inline decisions of clang. With `--local-budget` the 10 hottest unit functions had 1392 calls of VU0 operations out of line in place of 787.
  - Change: `eerecomp --hot-inline FILE` (needs `--hot-split`) puts `PS2_HOT_INLINE` (statement attribute `[[clang::always_inline]]`) before the VU0 macro operations and the FPU operations of the segments in FILE. `scripts/hot_inline.py` writes FILE from the PGO profile (segments with 99.9 % of the executions).
    - The helpers of the operations are `always_inline` only in the units of the option (`PS2_HOT_INLINE_HELPERS` in `units.hpp`). Without the option the units and the runtime give the same machine code as before.
    - The attribute does not change the PGO function hash: no profile warnings.
  - Static effect (Estimate from the profile): operation calls out of line in the 118 hot functions 193.5 M (`--local-budget`) and 106.5 M (base) to 3.9 M. The hot functions have 13.57 MiB (base 13.43 MiB).
  - Tests: the codegen tests, the autotests on x86-64 with `--hot-inline all` (54 PASS, the known DIFF `vu/lower/efu`), the fight on x86-64 from frame 10499 (pictures, sound and EE cycles equal with the option off, with the list and with `all`).
  - Board (`h10/s25.sh`, 3 runs each in turn, fight, frames 9500 to 11200):

    | Program | Units | Frame | Emulation thread |
    |---|---|---|---|
    | `vu/ps2run-p24` | `--local-budget` | 31.10, 31.10, 31.11 ms | 31.09 ms |
    | `vu/ps2run-p22` | and `--hot-inline`, list of 99.9 % | 30.80, 30.80, 30.78 ms | 30.77 to 30.79 ms |
    | `vu/ps2run-p23` | and `--hot-inline`, list of 99 % | 30.82, 30.81, 30.79 ms | 30.78 to 30.81 ms |

  - 8 of 8 pictures equal to `sbp/f_q17` and EE cycles equal for both programs.
  - Rejected in the same series (not in the fork):
    - A queue of 4 ticks for the SPU2 worker (`vu/ps2run-p25`). The emulation thread waits in `spu2::join` for 0.62 ms in each frame (0.41 ms at the next tick, 0.13 ms at register writes, 0.08 ms at register reads). The render of a tick needs 52 µs. With the queue the waits move to the register accesses: frame 31.07 to 31.10 ms against 31.10 to 31.11 ms. The sound was equal (md5 `062435046641bb6d42b2420dc9e53ce3`).
    - A bit for each word of the IOP memory in front of the hash table of the compiled IOP blocks (`vu/ps2run-p27`). The load of the hash slot has 32 % of the samples of `iop::execute`. With the bit filter: frame 31.18 to 31.24 ms against 31.12 to 31.13 ms, thus slower.
  - Rejected by the study (not built for the board): local copies of the guest registers with stores at the end of a segment (H21-2). Clang already moves these stores into the cold exit paths. The patch put more stores on the hot path.
- **K262 The accesses of a guard group use a 64-bit host address (`eerecomp --group-base`, H21-3): the emulation thread is 0.17 ms faster** (2026-11-22, board VU34, fork `1911a3c`).
  - Cause: with `--guard-groups` (K244) each member of a group made its host address again with a 32-bit `add` of its offset.
  - Change: `--group-base` (needs `--guard-groups`, off by default). The first access of a group keeps its guard and keeps the host address of the lowest offset in a 64-bit local variable. The other members use this address plus a delta of 0 or more. An access with a negative offset is not in a group (as before).
  - Static effect (heuristic count of the address adds, script of the study): all hot functions 79401 to 38758, instructions −0.58 %. The pairs `ldp` and `stp` go from 12087 to 24955. The 10 hottest functions grew by 0.50 %: the inline decisions of the PGO build changed again (K259).
  - Tests: the codegen tests, the new test `tests/hot_group_base.py` (the guard pointers at the ends of the RAM, of the scratchpad window and at 2^32, 53598 runs, 0 FAIL, now in `make check`), the autotests on x86-64 (54 PASS, the known DIFF `vu/lower/efu`), the fight on x86-64 from frame 10499 (pictures, sound and EE cycles equal). The PGO hashes do not change.
  - Board (`h10/pab.sh b28`, 3 runs each in turn, fight, frames 9500 to 11200):

    | Program | Units | Frame | Emulation thread |
    |---|---|---|---|
    | `vu/ps2run-p22` | K261 | 30.81, 30.78, 30.80 ms | 30.77 to 30.80 ms |
    | `vu/ps2run-p28` | and `--group-base` | 30.68, 30.61, 30.62 ms | 30.59 to 30.67 ms |

  - 8 of 8 pictures equal to `sbp/f_q17`, EE cycles 55545375724.
- **K263 Early Z test of the tile records in `gs_ttile` (`TT_ZPRE`, PLAN_PERFORMANCE G2): the menu frame needs 13.7 % fewer GS clocks, the fight frame 4.7 % fewer. On the board the menu frame goes from 28.80 ms to 24.47 ms** (2026-11-22, simulation and board VU37).
  - Idea: in the menu 47 % of the pixels fail the Z test (K264). A record of 4 x 2 positions whose pixels all fail uses lane clocks and `gs_tile` clocks for no result.
  - Design (generic `ZPRE` of `gs_ttile`, `TT_ZPRE` of `gs_core`, build value `GS_TT_ZPRE=1`):
    1. A queue of 16 records is between `gs_tri_dda` and the issue step.
    2. For each record the unit computes an upper bound of its Z from the Z plane. The bound is the plane at the lowest position of the record in the box, plus max(0, 3 DX) and max(0, DY). The clamp is the clamp of `gs_dda_eval` and of the Z format.
    3. The unit reads the Z tile of the record through the tile read port of `gs_pcache`. `gs_tile` has the priority on the port. The reads have their own page register in `gs_pcache` (`o_tir_sel2`).
    4. If the bound fails the Z test against the old Z of each covered pixel, the record does not go to the lanes.
    5. The head of the queue waits for the result if the port took its read (at most 12 clocks). The first record of a triangle always goes to the lanes, because it loads the copy of the planes.
  - Why the test is safe: all triangles of a tile chain have the same TEST. With ZTST GEQUAL or GREATER each Z write makes the Z larger. Thus a pixel that fails against an old Z also fails against the newest Z. `gs_core` enables the test only in the run state of `gs_tile` (the writes before the chain are in the memory).
  - Simulation errors that we found and corrected:
    - The copy wait (`o_cwait`) stayed on after a triangle without records, and the chain stopped.
    - A read waits while `gs_tile` uses the port. Its record can leave the queue in this time. After 32 records the number of the record was in use again, and the result went to an other record. Now a read stops when its record leaves the queue.
  - Testbench: the tile port model of `gs_core_tb` had one block for all pages after a miss. Now it has a page register for each slot, as `gs_pcache`: a request of a new page waits one clock, and only the page of the miss is blocked. The full menu frame without `TT_ZPRE` gives the same memory as before and 3155 more clocks.
  - Full frames (`gs_core_tb`, generics of VU34, `MEM_READY=0`, memory equal to the run without the test in each case):

    | Frame | Without the test | 2 page registers | 3 page registers | 3 page registers and head wait |
    |---|---:|---:|---:|---:|
    | Menu (K264) | 6415293 | 6087863 | 5857918 | 5538098 (−13.7 %) |
    | Fight (frame 10500) | 6191308 | 6060447 | 6022138 | 5899706 (−4.7 %) |

  - Without the upload of the state (about 1.05 M clocks, K233) the menu frame needs about 16 % fewer clocks.
  - Counters of the last version (menu): 58 % of the records do not go to the lanes. With 2 page registers 77 % of the read requests waited for the page register, because `gs_tile` and the test changed it in turn.
  - Tests with `MEM_READY=1` (random ready and page misses): 24 random cases (`core_random` FEATURES 4127 and 20511) and 16 cases of the new FEATURES bit 17 (Z field, then triangle strips with GEQUAL or GREATER, ZMSK 0 or 1, PSMZ32 or PSMZ24). 40 PASS. In 20 of these cases the test removed records.
  - Board VU35 (VU34 and `GS_TT_ZPRE=1`, md5 `877037fd47d4df5fa1af4da1b01f90bf`, 170197 LUTs, WNS −0.772 ns GS clock and −0.588 ns VU clock):
    - Fight (`h10/pab.sh v35`, 6 runs): 30.55 to 30.74 ms, 8 of 8 pictures equal to `sbp/f_q17`. The fight is CPU-bound, as before.
    - Menu (`m12/intro34.sh`): the first run after the boot gives 24.46 ms (VU34: 28.80 ms, −15.1 %). This result came 3 times. Each further run without a new boot gives 28.66 ms, also a menu run directly after a menu run.
  - Cause of the slow runs (counters of bitstream VU36): `zp_en` is '1', but the port takes no Z read and gives no miss. The number of a record (`n_id`) did not go to zero at a reset, but the write place of the queue (`q_wr`) did. The unit finds the place of a record from the bits 3 downto 0 of its number. After the CSR RESET of the game in the second run, no number agreed with its place, thus each request stopped (`zr_ok` = '0'). After the load of the bitstream both values were 0, thus the first run was correct. The pictures were correct in both cases, because a stopped request only removes no record.
  - Fix: a reset sets `n_id` to zero. A check of the simulation (`gs_ttile`, only in the simulation) compares the bits of the number with the place at each new record. The cases 2 and 4 of FEATURES bit 17 now start with a GS reset. `gs_core_tb` accepts a GS reset after the first quadword: it waits until `o_idle` is '1' and sets its memory to zero, as the fork runtime (MEM_CTRL CLEAR) and `render_reset` of the CPU GS. The old `gs_ttile` fails this test with the check of the number.
  - Counters for the measurement (`PERF_CLASS` and `TT_ZPRE`): counter 2 counts the clocks with `zp_en`, 3 the Z reads that the port took, 7 the Z reads with a page miss, 14 the results of the Z reads and 15 the records that the test removed. These counters also count their old events, thus subtract the values of a run without the test.
  - Timing: VU36 had WNS −1.790 ns on the path from `gs_tile` through the ready of `gs_pcache` to the clock enable of the Z address unit (`gs_addr` in `gs_ttile`). Two changes make the path shorter:
    1. A FIFO of 2 requests is between the address unit and the port. The ready of the port changes only the FIFO.
    2. `gs_pcache` has a second address input `i_tr_addr2` for the third page register. The late request signal of `gs_tile` then selects only the page register, not the address before the compare.
  - Final version (FIFO, second address, reset of `n_id`):
    - Full frames with `MEM_READY=0`: menu 5538713 clocks, fight 5901458 clocks. The memory is equal to the run without the test.
    - Random cases with `MEM_READY=1` (FEATURES 131089, 131103, 4127 and 20511, seeds 1 to 3, with the GS reset cases): 48 PASS.
  - Board VU37 (md5 `729b210fbf79e47560bad09b8bf03452`, 171427 LUTs, BRAM 282 of 312, WNS −0.705 ns GS clock and −0.609 ns VU clock, script `m12/v37.sh`):
    - Menu (`m12/intro34.sh`, 3 runs without a new boot): 24.47 ms, 24.46 ms and 24.47 ms. Thus the second and third runs are now as fast as the first run.
    - Fight (`h10/pab.sh v37`, 6 runs): 30.58 to 30.66 ms. 8 of 8 pictures equal to `sbp/f_q17`, EE cycles 55545375724, `CORE_STATUS` flags none.
- **K264 The title menu is a benchmark for the GS: it is GS-bound, the fight is CPU-bound** (2026-11-22, board VU34, PC dump, simulation).
  - The runs of `m12/intro.sh` (K223) start from the boot without keys. At the vsyncs 1500 to 5500 the game shows the title menu, not the intro cutscene. A PC run with the same start shows the menu at frame 3001.
  - Board (`m12/intro34.sh i34 vu/ps2run-p22`, VU34, S = 1): 28.80 ms for each vsync. The emulation thread needs 12.42 ms. The GS is busy in 99.7 % of the time, VU1 runs about 42 % of the time.
  - The class counters (`GS_PERF_CLASS`): textured triangles take 67 % of the GS clocks, the work of `gs_ttile` 77 %.
  - Dump of one menu frame (PC frame 3000, `gs_dump_stats`): 7498 primitives (7251 triangles of strips, 240 sprites), 8.37 M pixels, 36.5 pixels for each picture pixel. Of the textured primitives 80.5 % use PSMT4 with CLUT. Most primitives use the bilinear filter, ABE (99.6 %), ATE GEQUAL with AFAIL RGB_ONLY, ZTST GEQUAL and PSMZ24.
  - Simulation of the frame (`gs_core_tb`, generics of VU34, `MEM_READY=0`): 6412138 clocks with 2 texture lanes. 4 lanes give 5252453 clocks (−18.1 %), memory equal. The lanes are the limit: 0.84 groups for each raster clock.
  - Fate of the pixels (replay with the CPU GS): 47.2 % fail the Z test, 9.2 % write the old value, 43.7 % write a new value. 550437 of 1147897 records of 4 x 2 positions fail the Z test completely. A test with the maximum of the Z plane in the record finds 548444 of them (99.6 %), with 0 wrong results. This is the base of K263.
  - Rule: measure a GS change with the menu (`m12/intro34.sh`), and a CPU change with the fight (`h10/pab.sh`).
- **K265 Bitstream VU38 (VU37 and `GS_XF_TILE=1`): the menu frame goes from 24.47 ms to 23.76 ms** (2026-11-23, simulation and board).
  - The early Z test (K263) made the tile triangles faster. Thus the IMAGE transfers of the menu are now a larger part of the GS clocks.
  - Simulation of the menu frame (`gs_core_tb`, generics of VU37, `MEM_READY=0`): 5538713 clocks without and 4608557 clocks with `XF_TILE`, memory equal.
  - The stimulus starts with the upload of the GS memory of the saved state (K233). This upload alone needs 1048608 clocks without and 278556 clocks with `XF_TILE` (a run of only the upload). Thus the gain for the work of the game is about 160 k clocks (Estimate).
  - Bitstream VU38: md5 `e0ec7133df7128fcd4eb9bb3816899a3`, 172238 LUTs, BRAM 282 of 312, WNS −0.801 ns (GS clock) and −0.716 ns (VU clock). It is a measurement bitstream (Route).
  - Board (`m12/v38.sh`):
    - Menu (`m12/intro34.sh`, 3 runs without a new boot): 23.76 ms in each run (VU37: 24.47 ms).
    - Fight (`h10/pab.sh v38`, 6 runs): 30.57 to 30.60 ms. 8 of 8 pictures equal to `sbp/f_q17`, EE cycles 55545375724, `CORE_STATUS` flags none.
  - Other candidates of the same simulation: 4 texture lanes give 5276978 clocks (6 set bits) and 5324160 clocks (5 set bits) in place of 5538713. With the early Z test the gain of 4 lanes is only 4.7 % (K264 without the test: 18.1 %). The sprites of the menu (2.02 M pixels in 492 k clocks) already write about 4 pixels in each clock.
- **K266 Span scan of `gs_tri_cov` in the tile mode (`TT_SPAN`): the menu frame goes from 23.76 ms to 20.30 ms on the board** (2026-11-23, simulation and board VU41).
  - Probe T of the menu frame with `TT_ZPRE` and `XF_TILE`: in 1.18 M of 3.08 M clocks of the tile triangles the scan of `gs_tri_cov` is the limit (one scan step in each clock). The scan goes through all tiles of the box. It makes 2083125 steps for 917881 records (2.27 steps for each record).
  - Model (Python, the triangles of the menu dump from `gs_dump_stats`): a scan of only the tiles of the column range of each tile line needs 1.15 steps for each record with a margin of 1 column. No record is outside the range.
  - Oracle (simulation only, the range from `real` arithmetic): menu frame 4608557 to 3897525 clocks, memory equal. A first oracle also cut the sprites of the tile mode (box mode), thus the box mode has no span scan.
  - Design (generic `SPAN` of `gs_tri_cov` and `gs_tri_dda`, `TT_SPAN` of `gs_core`, build value `GS_TT_SPAN=1`):
    1. For each edge a serial divider gives the slope dx / dy with 16 fraction bits (17 clocks). One product gives the x of the edge at the first sample line.
    2. A pipeline of 3 stages gives the column range of one tile line in each clock into a FIFO of 4 entries.
    3. The scan loads the range of the next line in the clock of the last step of a line. The mask test of each tile does not change.
  - Check of the simulation: each range must hold the exact range of the triangle (`real` arithmetic). An empty exact range (a line outside the box) is accepted.
  - Results (`gs_core_tb`, generics of VU38, `MEM_READY=0`):

    | Frame | Without `TT_SPAN` | With `TT_SPAN` |
    |---|---:|---:|
    | Menu | 4608557 | 3901736 (−15.3 %) |
    | Fight (frame 10500) | 5043110 | 4852659 (−3.8 %) |

    The memory is equal to the reference in both frames. The scan makes 973855 steps for 917881 records (1.06).
  - After the span scan the texture lanes are the limit of the large triangles: 0.85 M clocks have 4 or more clocks for each record.
  - Problem 1, timing (VU39, VU38 with `GS_TT_SPAN=1`): WNS −1.467 ns, more than 2000 failing endpoints in `gs_tri_cov`. The path starts at `gs_vertex` (`prim_out.ptype`), goes through the start decision of `gs_core` (11 levels) to `i_start` of `gs_tri_cov`, and ends at the clock enables of `sxl` and `uxl`. In `p_fsm` the start had priority over all states, thus each register of the data path used `i_start` in its enable.
  - Fix 1: `p_fsm` decides the state first and then the start (the later assignment has priority). The registers of the data path do not use `i_start` now. Bitstream VU40: WNS −0.733 ns.
  - Problem 2, pictures (VU39 and VU40): 7 of 8 pictures equal to `sbp/f_q17`. In `frame_09000.ppm` 91 pixels (x 424 to 472, y 186 to 214) have a difference of 1 or 2 in a colour channel. The picture was the same in each run. The simulation of fight frame 9000 did not show it, but the simulation of frame 8999 (the other frame of the double buffer) did. There the check of the span failed at line 214: the span was L 420, R 422, but the triangle has the columns 421 to 459. The bottom edge of the triangle is almost flat (dy = 6 / 16 pixel, dx = 1791 / 16 pixel).
  - Cause: `resize` of a `signed` value to fewer bits keeps the sign bit. It is not a modulo operation. The product `e_dy0 * e_k` of the setup was larger than 2 ** 35 (dy0 = −1916, k = 19562496). Thus the x of the edge had an error of 2 ** 35. The far end of the edge was on the left, thus the span did not hold the right part of the line.
  - Fix 2: the setup takes the low 36 bits of the product. Then all x values are correct modulo 2 ** 36, and the true x of each line inside the edge fits in 36 bits.
  - Why the tests did not find it: the error needs a large slope (dx / dy above about 300) far below the top of the box, a sample line inside the flat edge, and the far end on the other side. The random triangles of `gs_tri_dda_pipe_tb` did not have this case. Now one half of the triangles with size 2048 have such an edge, to the left or to the right. With the old code the test fails at the first such triangle. With the fix: 3000 triangles, 0 errors.
  - Rule: to get the low bits of a `signed` value (modulo arithmetic), use a slice, not `resize`.
  - Tests: `gs_tri_dda_pipe_tb` in `make sim` (4 configurations, 2 with `SPAN_B`): 2000 triangles, 61570 records, 0 errors each. The loop "gs_core zpre" of `make sim` runs with `TT_SPAN` and `TT_COV2`. Fight frame 8999 with the fix: 5836371 to 3923221 clocks, the memory is equal to the run without `TT_SPAN`. In both runs two counter checks of `gs_core_tb` fail (accepted reads, texel items). This also occurs without `TT_SPAN` (frames 8999 and 9000), thus it is not an effect of the span scan. It is open.
  - Bitstream VU41 (VU38 with `GS_TT_SPAN=1` and both fixes): md5 `13e3969af4f9f457d3e8ba0bcdc959b6`, 177726 LUTs (77.1 %, VU38: 172238), BRAM 282 of 312, WNS −0.285 ns (GS clock) and −0.386 ns (VU clock). It is a measurement bitstream: the timing is not met.
  - Board VU41 (`m12/v41.sh`):
    - Menu (`m12/intro34.sh`, 3 runs without a new boot): 20.30 ms, 20.29 ms and 20.30 ms for each vsync (−14.6 %) (VU38: 23.76 ms).
    - Fight (`h10/pab.sh v41`, 6 runs): 30.56 to 30.70 ms for each frame, emulation thread 30.54 to 30.69 ms (CPU-bound, as before). EE cycles 55545375724, `CORE_STATUS` flags none.
    - Pictures: 8 of 8 equal to `sbp/f_q17`.
  - Probe P (generic `PROBE_P` of `gs_core`, simulation only): one line for each primitive with the clocks, the kind, the frame and the texture. In the menu frame the textured sprites of the post processing (bloom) need about 0.89 M of 3.90 M clocks at about 0.35 pixels for each clock. In a window of the post processing (1.55 M clocks), a line latency of 1 clock in place of 4 (new generic `TL_LAT` of `gs_core_tb`) gives −7.7 %, and a cache of 128 sets in place of 64 gives −2.1 %. An accept of the next line request in the clock of the response gives only −0.1 %.
- **K267 Profile of the fight with VU41: the emulation thread is the limit. The EE code needs 19.5 ms of each frame, the other parts about 10 ms** (2026-11-23, board VU41, `vu/ps2run-p28`, `m12/prof41.sh`).
  - PMU samples (`vb/perfsamp`, 30 s from 35 s, 2000 Hz, `m12/p41s.samp`, 164389 samples). The emulation thread has samples in 97.8 % of the time. One sample is 0.5 ms of CPU time, and the window has 966 frames. Thus a share of 1 % is about 0.3 ms of each frame.

    | Area of the emulation thread | Share | ms of each frame | M11f (K219, VU24) |
    |---|---:|---:|---:|
    | EE code (`gen::`) | 65.1 % | 19.5 | 25.9 |
    | VIF1 (dry decoder, `memcpy` of `pending`) | 12.4 % | 3.7 | 4.3 (with DMAC) |
    | IOP (interpreter, compiled blocks, kernel) | 9.9 % | 3.0 | 3.1 |
    | GS queue (`post_batch` and its `memcpy`) | 4.7 % | 1.4 | 1.6 |
    | SPU2 (`join`, `write`, `read`) | 3.5 % | 1.0 | 1.4 |
    | DMAC | 1.9 % | 0.6 | (in VIF1) |
    | Other | 2.5 % | 0.7 | |

  - Since M11f the EE code is 6.4 ms faster (K234, K235, K237, K238, K247, K250, K259, K261 and K262). The other parts did not change much.
  - The other threads: render 75 % of a CPU (`gsfpga_gif_write` 64.7 %), vector units 69 % (`vu1fpga::data` 19.8 %, `queue::post` and its `memcpy` 29 %, `transfer_words` 18.5 %, UNPACK 24 %), copy 18 %, SPU2 render 11.5 %.
  - PMU counters (`vb/perfcnt`, 30 s, `m12/p41c.cnt`), emulation thread: 1200 M clocks each second, IPC 0.545, 5.0 L1D refills, 5.8 L2 refills and 6.4 branch misses for each 1000 instructions. M11b (K219): IPC 0.59, 4.0, 5.0 and 5.3.
  - The thread has 20.0 M instructions in each frame (M11b: 27.2 M). The L2 refills are 116000 lines in each frame, the same as in K245 (117000). Thus the gains removed instructions, but not the misses of the L2. With 143 ns for each refill (K245), the misses can be up to 16 ms of the frame.
  - EE code by guest block (twin build with `-gline-tables-only`, the same `.text` as `vu/ps2run-p28`, `llvm-symbolizer`, the label `L_<address>` before the line):

    | Share of the EE code samples | Guest blocks |
    |---:|---:|
    | 25 % | 17 |
    | 50 % | 112 |
    | 75 % | 565 |
    | 90 % | 1650 |

  - 4274 blocks have samples. The hottest block (`0x00179C50`, unit `001E`) has 2.1 % of the EE code samples (about 0.4 ms of each frame). It is VU0 macro arithmetic (`MUL`, `ADDA`, `MADDA`, `MADD` with broadcast) and two FPU compares. Other hot blocks are of the same type.
  - Code of the units without a source line (line 0, register moves and spills, also the entry `switch`) has 8.7 % of the EE code samples.
  - Latency of a DDR load of the CPU (`vb/l2bench chase 64 4`, `m12/lat.sh`): 142.5 ns with the board idle, 166.9 to 169.7 ns during the fight (3 runs at 40 s). The GS, VU1 and the other threads use the same DDR. With 116000 refills in each frame, the added latency can be up to about 3 ms of the frame.
  - Result: the EE code alone (19.5 ms) is more than the real time target (16.67 ms). Thus changes to VIF1, IOP, the GS queue or SPU2 cannot give real time alone. No single guest block has more than about 0.4 ms.
- **K268 The VIF1 dry run takes the data of a split command from the new DMA block (H24): the emulation thread is 0.28 ms faster** (2026-11-23, board VU41, fork `70b2c94`, program `vu/ps2run-p41c`).
  - Count (x86-64, temporary counter, fight from `sbp/s8900.state`): in about 190 frames the emulation thread got 524288 VIF1 blocks with 58.9 M words. 99361 blocks left exactly one word in `pending`: the command word from the tag of a REF chain. The next block holds its data. Thus `transfer_words` copied the next block into `pending` (`resize` with `memset`, then `memcpy`) and ran the dry run on the copy.
  - The commands in `pending`: UNPACK V4-32 81 %, DIRECT 13 %, MPG 3.5 %. The DIRECT blocks are large, thus most of the copy came from DIRECT.
  - Change (`finish_dry` in `runtime/src/vif.cpp`): the emulation thread does the command in `pending` as `run_dry` does, with the data in the new block. UNPACK needs no data in the dry run, and `pending` can also hold a part of it. The other commands (DIRECT for the signal scan, MPG, STROW and the other ones) get a pointer into the new block when `pending` holds only the command word. The state, the history and the counts are the same as after the copy.
  - A first version for UNPACK only (`vu/ps2run-p41b`) gave no gain (30.73, 30.63, 30.61 ms against 30.59, 30.52, 30.60 ms). Its profile showed the `memcpy` of the DIRECT blocks.
  - Tests:
    - x86-64, `PS2_THREADS=1`, fight from `sbp/s8900.state` to frame 11200: the saved state is equal to the run without the change, EE cycles 55058770531 in both.
    - `make check` of the fork: 21 PASS, 0 FAIL. The autotests: NOT RUN (they run without the vector thread, thus without the dry run).
  - Board (`m12/e41.sh`, `h10/pab.sh e41`, 3 runs each in turn). Both programs come from the same build folder and the units of `vu/ps2run-p28` (`eerecomp` again, `.text` of `vu/ps2run-p41a` equal to `vu/ps2run-p28`):

    | Program | Frame | Emulation thread |
    |---|---|---|
    | `vu/ps2run-p41a` (without the change) | 30.56, 30.60, 30.60 ms | 30.56, 30.59, 30.58 ms |
    | `vu/ps2run-p41c` | 30.30, 30.28, 30.33 ms | 30.29, 30.28, 30.32 ms |

  - EE cycles 55545375724 in all runs. 8 of 8 pictures equal to `sbp/f_q17` (`sbp/f_e41a`).
  - The new branch changes the PGO hash of `transfer_words`. clang gave no warning for it, also with `-Wprofile-instr-out-of-date`. In `vu/ps2run-p41b` the dry loop was not inline in `transfer_words`. In `vu/ps2run-p41c` it is inline again.

- **K269 Machine function splitting (`-fsplit-machine-functions`) makes the fight slower: the profile puts hot blocks into the cold part. The CCI registers are not available from Linux, the QoS registers of the DDR controller are** (2026-11-23, board VU41).
  - Idea: K245 found that about 44 % of the L2 refills of the emulation thread are code lines. clang can move the cold blocks of a function into a separate part (`.cold`, section `.text.split`). Then the hot blocks are closer together.
  - Build `vu/ps2run-p42m`: the build of `vu/ps2run-p41c` with `CXXFLAGS=-fsplit-machine-functions`. In the unit objects the main parts have 4.41 MiB, the split parts 10.29 MiB. The linker puts all `.text.hot` sections together.
  - Board (`m12/f42.sh`, `h10/pab.sh f42`, 3 runs each in turn):

    | Program | Frame | Emulation thread |
    |---|---|---|
    | `vu/ps2run-p41c` | 30.30, 30.30, 30.44 ms | 30.29, 30.29, 30.42 ms |
    | `vu/ps2run-p42m` | 30.46, 30.57, 30.65 ms | 30.44, 30.56, 30.64 ms |

  - EE cycles 55545375724 in all runs, 8 of 8 pictures equal to `sbp/f_q17`.
  - PMU samples of `vu/ps2run-p42m` (`m12/n42m.sh`, 30 s): 10.6 % of the samples of the EE code are in the `.cold` parts. Thus the profile counts (BFI of the irreducible unit functions, see the study of H21) mark hot blocks as cold. Each jump to a `.cold` part goes to a far code line.
  - Result: rejected. A code layout from the profile needs correct block counts first.
  - QoS registers (`vb/rd32`, a read with a true 32-bit access, `m12/qosrd32.sh`). `devmem2 ADDR w` makes a 64-bit read on aarch64. It gave a bus error when the word at ADDR + 4 is not a register, thus do not use `devmem2` for these registers.
    - CCI-400 (QoS override of the slave interface S3 for the APU): `0xFD6E0000`, `0xFD6E0008`, `0xFD6E4100`, `0xFD6E4104` and `0xFD6E410C` give a bus error also with 32 bits. The CCI registers are secure only. BLOCKED.
    - DDR controller: `SCHED` 0x01002001, `PCCFG` 0x1. `PCFGR_n` and `PCFGW_n` are 0x200F for all ports (aging off). `PCFGQOS0_0` 0x0020000B, `PCFGQOS0_1` and `PCFGQOS0_2` 0x02000B03: on the CCI ports the read QoS 0 to 11 goes to LPR, 12 to 15 to HPR. `PCFGQOS0_3` to `PCFGQOS0_5` 0x00100003 (QoS 0 to 3 LPR, 4 to 15 VPR).
    - AFIFM of the HP ports: `RDCTRL` 0x3B0 (the QoS comes from the register), `RDQoS` 0, `WRQoS` 0. Thus the CPU and the GS reads are both in LPR.
  - A write of `PCFGQOS0_1` and `PCFGQOS0_2` (QoS 0 to HPR) is NOT RUN. The documentation does not say if these fields can change while the DDR controller runs. An error can stop the board, and then only a reset helps.

- **K270 VIF1 and the GS queue on the emulation thread: one call of `transfer_words` read the thread role up to 8 times. One read gives −0.30 ms** (2026-11-23, board VU41, fork `62793da`, program `vu/ps2run-p45r`).
  - PC samples of `vu/ps2run-p41c` (`m12/n41c.sh`, 30 s): VIF1 has 10.4 % of the emulation thread, the GS queue 5.3 %. In `transfer_words` (with the dry run inline) 30 % of the samples are on the load of the command word. About 25 % are in the start of the function: `shadow()`, `state()` and `hist_index()` each read the thread role (a TLS variable), and `gs::queue::vu_active()` is a call. `run()` did these steps again.
  - In `post_batch` about 40 % of the samples are in `wait_copies`: the emulation thread waits for the copy thread at `seal()`. 6 % are on the load of `sleeping`, which is in the cache line of `done`.
  - Host count (temporary counter, x86-64, fight from `sbp/s8900.state`): 96 % of the commands of the dry run are in DMA blocks with the same address, length and data as an earlier block. 21 % of the commands come from the scratchpad.
  - Experiments (board, `h10/pab.sh`, 3 runs each in turn against `vu/ps2run-p41c`, EE cycles 55545375724 and 8 of 8 pictures equal in all runs):

    | Experiment | Program | Frame | Reference |
    |---|---|---|---|
    | H27: in `wait_copies` the emulation thread copies the jobs that the copy thread has not taken (`m12/g43.sh`) | `vu/ps2run-p43q` | 30.29, 30.30, 30.28 ms | 30.30, 30.43, 30.31 ms |
    | H28: a table of 8192 entries keeps the positions of the command words of each block. Before the dry run, a prefetch of these positions (`m12/t44.sh`) | `vu/ps2run-p44t` | 30.90, 30.92, 31.00 ms | 30.46, 30.30, 30.31 ms |
    | H29: `transfer_words` finds the role, the unit copy and the history once and gives them to `run_ctx` (`m12/r45.sh`) | `vu/ps2run-p45r` | 30.02, 29.98, 30.01 ms | 30.32, 30.28, 30.33 ms |

  - H27 gives no gain: the DDR bandwidth sets the speed of the copy, thus a second copy core does not help. H28 is slower: with about 5200 blocks in each frame, the table read is a cache miss of its own. Both are rejected.
  - H29: the x86-64 run with `PS2_THREADS=1` to frame 11200 gives a saved state equal to the reference. `make check` of the fork: 21 PASS, 0 FAIL. The code of `transfer_words` goes from 8332 bytes to 3496 bytes.

- **K271 The DMA gives the tag words and the data after the tag to VIF1 in one call: −0.08 ms. A front cache of the IOP block lookup gives no gain** (2026-11-23, board VU41, fork `c3237de`, program `vu/ps2run-p46m`).
  - With the tag transfer (TTE) each tag of a VIF1 chain gave two calls of `vif::transfer_words`: the two upper words of the tag, then the data. For the tags with the data directly after the tag (CNT, NEXT, CALL, RET, END) the words and the data are one block in the host memory.
  - H30 (`run_chain` in `runtime/src/dmac.cpp`): one call gives the two words and the data in the same order. MFIFO, a block that wraps and the VU memory addresses keep the two calls.
  - PC samples of `vu/ps2run-p46m` (`m12/n46m.sh`, 30 s), emulation thread: `transfer_words` 8.4 %, `post_batch` 3.7 % and its `memcpy` 1.6 %, `iop::execute` 3.4 %. In `iop::execute` 40 % of the samples are on the first load of the hash table of the compiled IOP blocks (8192 slots, 128 KiB).
  - Host count (x86-64, temporary counter): about 5200 block lookups of the IOP in each frame. A direct-mapped copy of 256 entries in front of the table has the answer for 65 % of them. In the VU ring, the copies on the emulation thread are about 1.4 M pieces below 512 bytes (77 MB) against 0.2 M pieces of 512 bytes or more (648 MB) on the copy thread.
  - H31: the front copy of 256 entries (4 KiB) before the hash table, also for a pc without a block.
  - Board (`h10/pab.sh`, 3 runs each in turn, EE cycles 55545375724 and 8 of 8 pictures equal in all runs):

    | Experiment | Program | Frame | Reference |
    |---|---|---|---|
    | H30 (`m12/m46.sh`) | `vu/ps2run-p46m` | 29.94, 29.91, 29.94 ms | `vu/ps2run-p45r`: 30.01, 30.02, 30.00 ms |
    | H31 (`m12/i47.sh`) | `vu/ps2run-p47i` | 30.08, 30.08, 30.08 ms | `vu/ps2run-p46m`: 29.92, 30.15, 29.97 ms |

  - H30: the x86-64 run with `PS2_THREADS=1` to frame 11200 gives a saved state equal to the reference. `make check` of the fork: 21 PASS, 0 FAIL. Kept.
  - H31: the saved state is also equal, but the frame does not change. Between two IOP time slices the EE code also moves the lines of the small copy out of the caches. Rejected.

- **K272 The GS queue and a memo of the VIF1 dry run give no gain: the dry run of the emulation thread is at its limit without a new structure** (2026-11-23, board VU41, reference `vu/ps2run-p46m`).
  - H32: the positions in the rings use a mask in place of a division (all rings have 32 MiB), and `sleeping` of the copy thread has its own cache line. The PC samples had 4 % of `post_batch` on the division and 6 % on the load of `sleeping`.
  - Host count (x86-64, temporary counter, fight from `sbp/s8900.state`):
    - 74 % of the commands of the dry run come from blocks of REF tags (8.7 commands and 300 words for each block). 96 % of these commands are in a block with the same address, length and data as the last block at this address. The blocks come from 632 pages (static data of the models).
    - With the state of the unit on entry in the key, 85 % of the commands of the large blocks (16 words or more in the EE memory) are in a block that the dry run had before. All other blocks have 8.6 % (data after the tag) and 17 % (the two tag words and the scratchpad) of the commands.
  - H33: a memo of the dry run (`PS2_VIF_MEMO`, 8192 entries in sets of 4, about 200 bytes each). An entry holds the unit fields before and after the block, CODE, NUM, the counts of the commands and the last 8 commands of the history. Only blocks with the simple commands of `run_dry` that the dry run takes completely. Without a check of the data (oracle, for the upper limit of the gain only).
    - Check mode (`PS2_VIF_MEMO=2`, x86-64, frames 8900 to 9300): each hit also does the dry run and compares. 213467 hits, 89229 new entries, 0 differences.
    - Board (`m12/o49.sh`, `PS2_VIF_MEMO=1`): 1474705 hits and 769574 new entries in the 4 runs of the program.
  - Board (`h10/pab.sh`, 3 runs each in turn, EE cycles 55545375724 and 8 of 8 pictures equal in all runs):

    | Experiment | Program | Frame | Reference `vu/ps2run-p46m` |
    |---|---|---|---|
    | H32 (`m12/k48.sh`) | `vu/ps2run-p48k` | 29.97, 29.97, 29.98 ms | 29.95, 29.93, 29.91 ms |
    | H33 oracle (`m12/o49.sh`) | `vu/ps2run-p49o` | 30.60, 30.57, 30.62 ms | 29.96, 29.94, 29.96 ms |

  - H33 is slower without the cost of a write watch of the pages (`mprotect`). A new entry copies the 128 counts (1 KiB) and compares them, and the table (1.6 MiB) is a cache miss of its own. A hit saves the read of about 9 command words. Thus the gain stays below about 0.3 ms also with a better entry. Both are rejected. The code of H33 is not in the fork.

- **K273 An IR level profile (`-fprofile-generate`) in place of the front end profile makes the fight 0.83 ms faster. With correct block counts, machine function splitting gives no gain** (2026-11-23, board VU41, program `vu/ps2run-p55r`).
  - Question: why did machine function splitting (K269) put 10.6 % of the samples of the EE code into the `.cold` parts? Do the hot blocks have no count in the profile, or are the block frequencies wrong?
  - The hot blocks in the `.cold` parts have counts in the profile (example: `unit_001A`, label `L_0016B308`, 35000 to 50000 runs, BFI 3, study of H21). The unit functions are irreducible (an entry `switch` and many `goto`). From a front end profile, BFI gets only the branch weights, and it does not find correct block frequencies in such a function.
  - An IR level profile also gives the counts of the headers of the irreducible loops (`!irr_loop`). BFI uses them.
  - Measurement of the cold share: PC samples on the board (`m12/nprof.sh`, 30 s, 2000 Hz) and the `.cold` symbols of the program. A measurement on the PC (source lines of the samples of `vu/ps2run-p46m` in a build with `-gline-tables-only`) gave 26.8 % in place of 10.6 %. The cold miss paths of an access have the same source line as the hot path.

    | Build (the units of `vu/ps2run-p46m`) | Program | Unit samples in the `.cold` parts |
    |---|---|---:|
    | Front end profile v8, `-fsplit-machine-functions` | `vu/ps2run-p50m` | 10.59 % |
    | The same with `-mllvm -use-iterative-bfi-inference` | `vu/ps2run-p51i` | 14.00 % |
    | IR level profile, `-fsplit-machine-functions` | `vu/ps2run-p54m` | 1.16 % |

  - Training run (`m12/g52.sh`, instrumented program `vu/ps2run-p52g`): 49.15 ms for each frame, EE cycles 55545375724. Profile `firmware/build/zcu106/recomp/pgo/gow2-fight-ir1.profdata`. The build gave no hash warning.
  - The instrumented build must have `-DPS2_VU_MACRO_INLINE=1` as the optimized build. The IR level hash changes with this value. The toolchain file has the new value `RECOMP_PGO_IR=1` for the instrumented build. `RECOMP_PGO_USE` finds the kind of the profile in the file.
  - Effect on the code: the hot unit functions have 15.31 MiB in place of 13.50 MiB, and 38259 calls in place of 44902. All FPU operations (`fp::ee::mul`, `add`, `sub`, `cvt`) are inline now. The hot functions have no new calls of a slow path (objdump, K237).
  - Board (`h10/pab.sh`, 3 runs each in turn, EE cycles 55545375724 and 8 of 8 pictures equal to `sbp/f_q17` in all runs):

    | A/B | Program | Frame | Emulation thread | Reference |
    |---|---|---|---|---|
    | `m12/u53.sh` (`u53`) | `vu/ps2run-p53u` (IR profile, units only) | 29.10, 29.11, 29.10 ms | 28.78, 28.81, 28.80 ms | `vu/ps2run-p46m`: 29.93, 29.93, 30.13 ms |
    | `m12/u53.sh` (`m54`) | `vu/ps2run-p54m` (with `-fsplit-machine-functions`) | 29.09, 29.20, 29.09 ms | 28.81, 28.96, 28.81 ms | `vu/ps2run-p53u`: 29.10, 29.10, 29.10 ms |
    | `m12/r55.sh` | `vu/ps2run-p55r` (toolchain file, the C code also with the profile options) | 29.08, 29.11, 29.10 ms | 28.78, 28.84, 28.83 ms | `vu/ps2run-p53u`: 29.10, 29.11, 29.11 ms |

  - In `vu/ps2run-p55r` the render thread needs 20.86 ms in place of 21.13 ms. The cause is not known: the training build had the profile options only for the C++ code (`CXXFLAGS`). Thus the profile has no counts for the C code (`gsfpga_gif_write` is not in it), but its code changed.
  - A training run with `RECOMP_PGO_IR=1` of the toolchain file (C code also instrumented) is NOT RUN. The options of this path are the same as those of the training build.
  - Result: the IR level profile is the new method (`README.md`, "Game program with PGO"). Machine function splitting is rejected also with correct counts. Thus the split of hot and cold code in a function gives no gain here (the L2 refills were not counted). A better code layout must put the hot blocks of different functions together.
  - The frame (29.10 ms) is now 0.3 ms longer than the emulation thread (28.8 ms).

- **K274 Stall counters of the emulation thread: 18 % of the clocks wait for an instruction cache miss. A denser layout of the hot code does not decrease this time** (2026-11-23, board VU41, program `vu/ps2run-p55r`).
  - Cortex-A53 stall events (`vb/perfcnt` with raw events, `m12/st55.sh`, 30 s of the fight). The meanings come from the event list of the A53 (oprofile, Linux perf). Erratum 855827 says that some PMU counts can be inaccurate.

    | Event | Meaning | Share of the clocks of the emulation thread |
    |---|---|---:|
    | 0xE1 | The instruction queue is empty, and an instruction cache miss is in progress | 18.1 % (about 5.2 ms of each frame) |
    | 0xE7 | The Wr stage waits for a load miss | 22.6 % |
    | 0xE6 | Interlock of an Advanced SIMD or FP instruction | 5.7 % |
    | 0xE4 | Other interlock | 5.1 % |
    | 0xE5 | Interlock of an address calculation (AGU) | 1.4 % |
    | 0xE0 | The instruction queue is empty for an other cause | 1.1 % |
    | 0xE2 | The instruction queue is empty, and a micro TLB miss is in progress | 1.0 % |
    | 0xE8 | Stall because of a store | 0.8 % |

  - The thread has 8.1 M L1I refills and 3.7 M L2 refills each second. Each L1I refill gives 26.5 clocks of 0xE1 on average. The data does not show if the 0xE1 clocks come mostly from L1I refills that hit the L2 or from the code lines that come from the memory (K245: about 30 % of the L2 refills are code lines of the units, at 170 to 220 clocks each).
  - Experiment (H36): machine function splitting with the IR level profile and a lower cutoff (`-mllvm -mfs-psi-cutoff`). The lower the cutoff, the more blocks go into the `.cold` parts. The hot parts of the unit functions are together in one area of about 1.6 MiB.
  - Board (`m12/c56.sh`, 2 runs each in turn, EE cycles 55545375724 in all runs):

    | Program | Cutoff | Hot unit code | Frame | L1I refills | 0xE1 | Unit samples in `.cold` |
    |---|---|---:|---|---:|---:|---:|
    | `vu/ps2run-p55r` | No split | 15.31 MiB | 29.23, 29.15 ms | 8.1 M/s | 18.2 % | 0 |
    | `vu/ps2run-p56a` | 999000 | 3.34 MiB | 29.22, 29.14 ms | 8.4 M/s | 18.3 % | Not measured |
    | `vu/ps2run-p56b` | 990000 | 2.59 MiB | 29.37, 29.34 ms | 8.4 M/s | 18.7 % | 14.6 % |
    | `vu/ps2run-p56c` | 950000 | 2.09 MiB | 29.90, 29.92 ms | 9.5 M/s | 19.9 % | 34.0 % |

  - The L2 refills did not change (3.64 M to 3.74 M each second).
  - Result: the code that the thread runs in a frame does not become smaller when the blocks that it does not run go to an other area. MachineBlockPlacement already puts the cold blocks at the end of each function. Each block that goes into `.cold` and runs adds a far jump. Thus we expect no large gain from a better layout of the blocks. A layout across the functions with basic block sections of a newer clang is NOT RUN. The time of the instruction cache misses only becomes smaller with less code in the hot path (fewer host instructions for each guest instruction).

- **K275 The VU0 macro operations check a high result one time for each segment, not for each operation (`eerecomp --defer-high`). The fight is 0.37 ms faster. A second limit at about 28.7 ms stops a larger gain** (2026-11-23, board VU41, fork `4419782`, program `vu/ps2run-p58d`).
  - PC samples of `vu/ps2run-p55r` (`m12/p55r.samp`, twin build with line tables): the VU0 macro code has 32.7 % of the samples of the units. The check of the high result (`high_result`: `umaxv`, `fmov`, `cbnz`) has 10.3 %, `cut` of the add about 11 %, the test of `g_macro_flags` in each operation 1.4 %.
  - Oracle (temporary build, not exact, not committed): `high_result` always false. Emulation thread 27.20 ms against 28.83 ms, frame 28.70 ms against 29.11 ms (3 runs each). The EE cycles change (55545375728), 0 of 8 pictures equal.
  - Host count with temporary counters (frames 8900 to 9300): 33554432 operations, 119416 with a high result in a lane (0.36 %), 1956 with a high result in a lane of dest (0.006 %). A lane outside dest does not change the register.
  - 88 % of the samples of the operations are in runs of two or more operations without a memory access between them.
  - Change (fork `4419782`): the option `--defer-high` of `eerecomp` (with `--hot-split`). In a group of `group_macro_ops`, each segment of two or more operations between the memory lines uses the new `_rzd` forms. These collect the high lanes of dest in `ps2_hi` and have no branch. The segment keeps a copy of each register that it writes. At its end `vu::redo` checks `ps2_hi` and `g_macro_flags` one time. If it is true, the registers go back to the copies and the segment runs again with the `_rz` forms. 3181 segments in the GoW2 units.
  - Tests:

    | Test | Level | Result |
    |---|---|---|
    | Units without `--defer-high` byte-equal to the units of `vu/ps2run-p55r` | Host | PASS |
    | `ps2vumacrotest`, deferred segments against the normal forms, flags on and off | Board (aarch64), 625000 segments, 32 % ran again | PASS |
    | `ps2vumacrotest` | Host (AVX2) | PASS |
    | Fight from `sbp/s8900.state` to frame 11200, each segment runs two times (`PS2_VU_REDO_ALWAYS`), state equal to the reference | Host | PASS |
    | `make check` (recomp, 21 tests) | Host | PASS |

  - New IR level profile `gow2-fight-ir58.profdata` for the new units (training run 48.07 ms for each frame, EE cycles equal).
  - Board (`m12/d58.sh`, 3 runs each in turn):

    | Program | Frame | Emulation thread | Fence wait for each display frame |
    |---|---|---|---|
    | `vu/ps2run-p58d` | 28.72 to 28.74 ms | 27.76 to 27.81 ms | 13.46 ms |
    | `vu/ps2run-p55r` | 29.10 to 29.11 ms | 28.82 to 28.84 ms | 12.49 ms |

  - EE cycles 55545375724 in all runs, 8 of 8 pictures equal to `sbp/f_q17`.
  - The emulation thread is 1.04 ms faster, but the frame is only 0.37 ms faster. The fence wait of `PS2_GS_FPGA_ASYNC` increases by 0.97 ms for each display frame. The oracle also stopped at 28.70 ms. K276 identifies the second limit: VU1 in the FPGA in the second half of the window.

- **K276 The limit at 28.7 ms: VU1 in the FPGA in the second half of the window, the emulation thread in the first half** (2026-11-23, board VU41, program `vu/ps2run-p58d`).
  - Counters of the A/B runs of K275 (`sbp/d58_*.cnt`, `sbp/o57_*.cnt`, 5 s samples, GS clocks at 200 MHz). The values for each 5 s are equal within 1 % in the 3 runs of each program:

    | Time after the load | Frames (about) | GS busy | VU1_ACT | VU1_RUN | VU1_STARVE |
    |---|---|---:|---:|---:|---:|
    | 15 to 30 s | 9400 to 9950 | 92 % to 98 % | 88 % to 96 % | 82 % to 92 % | 2.5 % |
    | 35 to 65 s | 10050 to 11200 | 79 % to 89 % | 98.3 % to 100 % | 95 % to 97 % | 2.3 % to 2.6 % |

  - The oracle without the high check (`vu/ps2run-p57o`, K275) has the same values. XSTALL (VU1 waits for the GS) is 0 % in most samples.
  - VU1 does 0.92 pairs for each VU clock in a program (160 MHz), in all samples. The fight has 4.06 M pairs for each frame. At 1 pair for each VU clock, VU1 needs at least 25.4 ms for each frame.
  - Run with `PS2_GS_FPGA_VERBOSE=1` (`m12/v60.sh`, frame 28.89 ms):

    | Frames | Time between two vsyncs | Wait for a free job of the present thread |
    |---|---:|---:|
    | 9500 to 10300 | 27.87 ms | 0.010 ms |
    | 10300 to 11200 | 29.85 ms | 0.009 ms |

  - The present thread does not stop the emulation (`kMaxJobs` 3 is never full). The first part (27.87 ms) agrees with the CPU time of the emulation thread (27.8 ms). The second part agrees with VU1_ACT of 100 %.
  - Run with `PS2_QUEUE_STATS=1` (`m12/q59.sh`): the render ring and the VU ring have 0 producer stalls. The producer of `PS2_VIF_COPY` (the emulation thread) waits about 29.5 ms in each second for the copy thread (`Ring::wait_copies`, a spin loop). That is about 0.85 ms of each frame in the CPU time of the emulation thread.
  - Result: a faster emulation thread gives a gain only in the first part, and a faster VU1 only in the second part. This explains the small frame gain of K275 (−0.37 ms for −1.04 ms of the emulation thread).
  - Bounds for each frame: VU1 about 28.6 ms in the second part (25.4 ms without stalls), emulation thread 27.8 ms, GS about 24.7 ms. The real time target (16.67 ms) needs about 1.5 pairs for each VU clock at 160 MHz. A core with one pair for each clock cannot give this.
- **K277 A second VU1 core: the dependence study is K201 and K202. On VU41 the two cores still do not fit, and a faster VU1 gives at most about 1 ms** (2026-11-23, reports and board counters, no new run).
  - The dependences between VU1 programs of the fight are known (K201, K202, `PLAN_PERFORMANCE.md` section 12). The next program reads the buffer headers 315, 656, 246 and 587 and single lanes of the qwords 928, 929, 656 and 0x13B. All programs read VF5.z before they write it.
  - The last write of a dependent qword is not at a constant PC. Thus a safe second core needs speculation and rollback (`vu1_dual`). Its HDL simulation gives the factor 1.55 (K202).
  - The factor 1.55 is against the core of that time (1.478 VU clocks for each pair, section 12.1). The core of VU41 needs about 1.09 clocks for each pair (0.92 pairs for each clock, K276). `vu1_dual` does not have `LBYP` and the faster core (`vu1_port.vhd`, generics `LBYP` and `VFAST`). Thus `vu1_dual` as it is gives only about 1.14 against the core of VU41 (estimate).
  - With the faster core in the two cores and the factor 1.55, VU1 does about 0.92 × 1.55 = 1.43 pairs for each clock. The target needs about 1.5 (K276). The area of the faster core in two cores is not in the numbers below.
  - Area of VU41 (`firmware/build/zcu106/vu41`): 177726 LUTs (77.1 %), 282 of 312 BRAM tiles.
  - `vu1_dual` has 101915 LUTs in OOC (K230). One `vu1_core` has about 35 k to 38 k LUTs (K202, K205). Thus V1 needs about +64 k LUTs, about 242 k LUTs (105 %). V5 (two threads, about +48 k, K230) gives about 226 k LUTs (98 %). Neither fits.
  - Two cores without speculation need about +37 k LUTs (93 %). This is not safe, because the release PC changes (K201). VU23 did not route with 5.5 k LUTs more than VU22 (K209).
  - Gain ceiling (estimate): only the frames 10300 to 11200 (53 % of the window) are VU1-bound (K276). With an unlimited VU1 they go from 29.85 ms to about 27.9 ms (the emulation thread). Thus the window gets about 0.9 ms to 1.0 ms faster, to about 27.9 ms. The CPU time of the emulation thread in the second part alone was not measured.
  - With one core, the fight needs at least 25.4 ms on this device (K276). For 16.67 ms, about 65 k LUTs must become free, or VU1 must do about 35 % fewer pairs.
  - Result: V1 and V5 stay BLOCKED by area. In the second part, only less VU1 time of one core gives a gain: VU1_RUN is 95 % to 97 % of VU1_ACT, VU1_STARVE is about 2.4 %, and VU1 does 0.92 pairs for each clock (K276). In the first part, only the emulation thread gives a gain. The next work is the two together.
- **K278 The deferred VU0 operations: two-lane forms and a cut with a table make the emulation thread 0.39 ms faster. A help of the producer for the copy jobs gives nothing** (2026-11-23, board VU41, fight frames 9500 to 11200, 3 runs in turn with `h10/pab.sh`, EE cycles 55545375724, pictures 8 of 8 equal to `sbp/f_q17`).
  - Profile of the fight (`m12/p59s.samp`): `cut()` of the add and sub forms is about 7 % of the samples of the emulation thread. The A53 does a 128-bit vector instruction in two clocks and a 64-bit vector instruction in one clock.
  - Two-lane forms (fork `4827018`): an `_rzd` operation with a dest of only x and y (or only z and w) uses 64-bit vectors. `PS2_VU_HALF(dest)` selects the form. The units give dest as a constant, thus the compiler removes the choice.
  - Clang makes `__builtin_constant_p` false in a function that is not `always_inline`. Thus `PS2_VU_HALF` tests only the value. With `__builtin_constant_p`, the test binary had no `.2s` operation.
  - The test `tests/vu_macro_simd.cpp` calls each `_rzd` form with the 16 values of dest as constants. A wrong mask in `cut2` gives FAIL (1224 of 125000 segments different).
  - Cut with a table (fork `b4bbb82`): UQSUB on the exponent bytes gives for each operand the amount by which its exponent is smaller. TBL changes this amount to the shift of a mask of low bits. The form has 10 vector instructions, the old form had 14.
  - Micro benchmark on the ZCU106 (`vb/cutb`, CPU 2): an add with cut needs 20.2 ns instead of 24.4 ns. 16 million random lanes give the same operands as the old form.

    | Program | Change | Frame | Emulation thread |
    |---|---|---:|---:|
    | `vu/ps2run-p58d` | reference (K275) | 28.74 ms | 27.79 ms |
    | `vu/ps2run-p60h` | two-lane forms | 28.70 ms | 27.65 ms |
    | `vu/ps2run-p61t` | two-lane forms and cut with a table | 28.62 ms | 27.40 ms |

    The values are the medians of 3 runs. The p61t row is from the A/B against p60h (p60h 28.71 ms, 27.66 ms in that A/B).
  - H39, rejected: in `Ring::wait_copies`, the producer copies the open jobs of the `PS2_VIF_COPY` copier from the last job. A/B against p58d: frame 28.74 ms against 28.73 ms, emulation thread 27.80 ms against 27.78 ms. The wait time is in the job that the copier does at that time.
  - The frame goes down less than the emulation thread, because the frames 10300 to 11200 are VU1-bound (K276).
- **K279 VU42: a GIF ring reader FIFO of 128 quadwords removes most of VU1_STARVE. The fight gets 0.16 ms faster** (2026-11-23, bitstream VU42, simulation and board).
  - Cause: `gs_gifdma` takes a burst of 16 beats only when the FIFO has room for all beats. With `FIFO_DEPTH` 32, only 2 bursts are open. The read time of the FPGA AXI port was not measured. `vu1_port` is between `gs_gifdma` and `gs_core`. VU1_STARVE counts the GS clocks in which a CODE, DATA or PASS command of `vu1_port` waits for the next quadword of the ring (about 2.4 %, K276). Estimate: with 2 open bursts the reader did not supply the quadwords fast enough.
  - Change: the generic `GIF_FIFO` of `gs_top_axi` (Tcl value `GS_GIF_FIFO`, default 32) goes to `FIFO_DEPTH` of `gs_gifdma`. VU42 has the values of VU41 and `GS_GIF_FIFO=128` (8 open bursts).
  - Simulation: `make sim`, `gs_gifdma` unit test with the new configuration `-gFIFO_DEPTH=128 -gMAX_LAT=40 -gGAP_PCT=20 -gSEED=11`: PASS (48 trials, 0 errors). The other 5 configurations and the two chain tests: PASS. The testbench puts the error beat of an RRESP trial into the ring also with a large FIFO.
  - Route (`firmware/build/zcu106/vu42`): 177939 LUTs (77.2 %, VU41 177726), 282 BRAM tiles. WNS −0.661 ns (GS clock) and −0.667 ns (VU clock), VU41 had −0.285 ns and −0.386 ns. The worst paths are in `gs_core` (GS clock) and in the VU1 core (VU clock), not in `gs_gifdma`. VU42 is a measurement bitstream: the timing is not met. md5 of the `.bit.bin` is `6edd13d27384d314c7f1b08357f1add4`.
  - Board, fight frames 9500 to 11200, `m12/v42.sh` (the A/B of K278 on VU42, 3 runs in turn):

    | Program | VU41 frame | VU42 frame | VU42 emulation thread |
    |---|---:|---:|---:|
    | `vu/ps2run-p61t` | 28.62 ms | 28.46 ms | 27.35 ms |
    | `vu/ps2run-p60h` | 28.71 ms | 28.55 ms | 27.63 ms |

    Pictures 8 of 8 equal to `sbp/f_q17`, EE cycles 55545375724.
  - Counters of the fight (`sbp/v42_ps2run-p61t_1.cnt` against `sbp/h61_ps2run-p61t_1.cnt`, intervals of 5 s from 25 s to 65 s): VU1_STARVE 2.3 % to 2.8 % before, 0.1 % to 0.2 % now. VU1_RUN in the VU1-bound part 96.8 % to 97.1 % before, 97.7 % to 97.9 % now. VU1 does 0.914 to 0.928 pairs for each VU clock in both.
  - Title menu (`m12/i42.sh`, 3 runs): 20.30 ms for each vsync, as with VU41. The menu is GS-bound.
  - In the VU1-bound part (interval 55 s), the time without a program (100 % − VU1_RUN, with VU1_ACT at 100 %) went from 2.9 % (VU41) to 2.1 % (VU42). K280 gives the parts of this time. (An earlier version of this entry gave "0.5 % to 2.0 %" for ACT − RUN − STARVE. That value is wrong, because VU1_STARVE and VU1_RUN can be 1 in the same clock.)
- **K280 VU1: the time without a program in the VU1-bound part. About two thirds come from commands that wait for the end of a program, most of them PASS packets of PATH2** (2026-11-23, HDL, x86 GS dump, board counters of K279).
  - HDL (`vu1_port.vhd`, the rules only): VU1_RUN is 1 in the states `X_START` and `X_WAIT` and while a program is in work (`r_busy` with `DOVL`). VU1_STARVE is 1 in the states `X_CODE`, `X_DATA` and `X_PASS` while the command FIFO is empty. With `DOVL`, a DATA command without sync runs while a program is in work. Thus VU1_STARVE and VU1_RUN can be 1 in the same clock. The size of this overlap was not measured.
  - Board (K279): in the VU1-bound part VU1_ACT is 100 %, VU1_RUN 97.1 % (VU41) and 97.9 % (VU42). Thus 2.9 % and 2.1 % of the time have no program. VU1_XSTALL is 0.0 % in these intervals: a full PATH1 FIFO is not a cause.
  - Dump: `PS2_THREADS=0 PS2_GS=cpu PS2_VU1_FPGA=1 PS2_GS_DUMP=<file> build/native-gow2/ps2run --disc game/disc.iso --game-dir game --frames 10304 --load-state sbp/s8900.state $(cat sbp/presses.txt)` (fork `b4bbb82`, in `/var/tmp/hb/gow2` of the board root file system, 2 min 44 s, 9.9 GB). Then `firmware/recomp/tools/vu1gaps/vu1gaps.py <file> 10300 10302`. The VU1 commands are in the GIF records of path 1, the PATH2 packets in path 2. The dump has no path 3 in these frames.
  - Result for each frame (the frames 10300 to 10302 are almost equal):

    | Command | Commands | Quadwords | Quadwords after the end of a program |
    |---|---:|---:|---:|
    | RUN | 2015 | – | – |
    | DATA without sync | 11357 | 431882 | 4270 |
    | DATA with sync | 379 | 9426 | 9152 |
    | CODE | 81 | 5622 | 4866 (2 VU clocks each) |
    | PASS (PATH2) | 207 | 47720 | 45525 |

    Only about 77 of 2015 gaps between two programs have a CODE, a DATA with sync or a PASS. These commands and the commands behind them in the ring wait for the end of the program.
  - Estimate: about 69k VU clocks for each frame without a program (one clock for each quadword, two for CODE). That is about 0.43 ms at 160 MHz. The board value is about 0.6 ms (2.1 % of about 29.5 ms). The rest is not known. Candidates: the wait of a PASS for the last XGKICK packet, and DATA without sync that is not complete when a short program ends (the dump has no program lengths).
  - PASS is the largest part: 45525 VU clocks, about 1.0 % of the VU1 time of a frame. The 8 largest PASS packets are IMAGE transfers of 4097 quadwords (textures through PATH2). The median PASS packet has 5 quadwords. The largest run of PASS packets without a VU1 command between them has 4104 quadwords.
  - Comparison with the stalls in the programs (K253, fight record of 1149974 clocks): flag words 2.4 %, lower hazards 1.6 %, upper operands 1.6 %, EFU 0.7 %. PASS (1.0 %) is not the largest item.
  - A separate buffer for the PASS data keeps the order of the ring only if the PASS data goes to `gs_core` after the last XGKICK packet of the program before it (K163). For no wait of the ring, the buffer needs at least 4104 quadwords (about 16 BRAM tiles, VU42 has 30 free). Gain ceiling (estimate): about 0.28 ms in the VU1-bound part, about 0.15 ms in the window.
- **K281 VU1: the flag words wait fewer clocks with an early MAC, a lookup for the next pair and two flag events in one clock (`GS_VU_FAST` bit 64, `FLNEXT`). Bitstream VU43: fight 28.46 to 28.17 ms** (2026-11-23, simulation, OOC route, full route, board).
  - Problem: a lower word that reads the flags (FMAND, FMEQ, FMOR, FCAND, FCGET and others) waits until `vu_flags` completes all flag events up to its cycle. In the fight record (1149974 clocks to the ends of the programs), these words waited 27284 clocks (2.4 %, K253).
  - Part 1, early MAC (`vu_fmac` generic `EMAC`): for ADD and SUB, the unit calculates the Z and S flags from the operands one clock before the result. This is correct when both exponents are 0, or when the larger exponent is 27 or more. A small exponent can change the result only through the rounding. `vu_flags` uses the early MAC when it has no MAC in the queue and no write-back with flags in this clock. It then ignores the flags of the next write-back.
  - Part 2, lookup for the next pair: in the clock of the issue, `vu_flags` calculates the flag values for the cycle t+2. The next pair can use them if it issues one clock later. Conditions: no FSSET or FCSET, no pending event with a cycle of t+2 or less, and no write of a VF lane, a VI register or Q that the pair reads and that is not complete.
  - Part 3: a CLIP event and an event of the upper flags change different rings. When no FSSET is in work, `vu_flags` does both in the same clock.
  - Rejected: an early MAC for MADD and MSUB. In 67 % of the lanes, the ACC value comes from the write-back of the same clock. Only about 25 % of the lanes have a known ACC one clock early.
  - Simulation, fight record: the clocks went from 1149974 to 1133048 (−1.47 %). The wait of the flag words went from 27284 to 10358 clocks. 13966 flag words now wait 0 clocks, 4438 wait 1 clock and 2960 wait 2 clocks. The flag values at each flag word (22063 lines of address, MAC, status and clip) are equal to the base. `vu_fmac_tb` with `EMAC`: 5004 of 20000 operations have an early MAC, 0 errors. A negative control (`ENEG`) fails as necessary.
  - OOC route of `vu1_core` at 6.25 ns: base +0.041 ns and 40451 LUTs, `FLNEXT` +0.037 ns and 44970 LUTs. The first version had −0.322 ns: the lane mask from the code URAM went through the lookup to the output registers. A select of the hot lanes (`hot`) and output registers without the lookup condition removed this path.
  - Full route VU43 (VU42 with `GS_VU_FAST=127`): 180723 LUTs (78.4 %), WNS −1.086 ns (GS clock, path from `gs_tile` to `gs_pmem`, not in VU1) and −0.876 ns (VU clock, `vu_fmac` and `vu_flags`). VU42 had −0.661 ns and −0.667 ns. It is a measurement bitstream.
  - Board, `m12/v43.sh`, 3 runs each in turn: `vu/ps2run-p61t` 28.14 to 28.20 ms for each frame (VU42 28.46 ms), `vu/ps2run-p60h` 28.24 to 28.25 ms. 8 of 8 pictures equal to `sbp/f_q17`, EE cycles 55545375724. VU1 pairs for each VU clock: 0.92 to 0.935 (+1.6 %). In the VU1-bound part VU1_ACT stays at 100 %.
  - Board, title menu, `m12/i43.sh` (3 runs of `vu/ps2run-p22`): 20.29 to 20.30 ms for each vsync, equal to VU42. The menu is GS-bound.
- **K282 The two Cortex-R5F cores (RPU) do not help the EE side. The limit is one serial thread, not the load of all A53 cores. The IOP side is not a candidate either: the R5F needs 6 to 7 times the A53 time for the IOP instructions (K285)** (2026-11-24, analysis of K217, K245, K258, K267 and K276, no measurement, R5F test NOT RUN).
  - Question of the user: can work move to the R5F cores, because the CPU is busy? Before this analysis, nobody tried the RPU in fpga-ps2.
  - Board software (2026-11-24, correction of the first version of this entry): the kernel of the NFS root has `CONFIG_XLNX_R5_REMOTEPROC=y`, `CONFIG_ZYNQMP_IPI_MBOX=y` and RPMSG. The HDMI DTB has two reserved regions of 256 KiB (`rproc_0_fw_image` at 0x3ED00000, `rproc_1_fw_image` at 0x3EF00000) and an IPI mailbox, but no node for the R5F cluster. The overlay of fpga-ps2 (`firmware/recomp/dts/`, `build-gs-dtb.sh`) can add the node. The base design does not change.
  - Facts of the RPU on the ZCU106:
    - Two Cortex-R5F cores (ARMv7-R, 32 bit), clock 500 MHz in the PS configuration of the base system (`CPU_R5_CTRL`, IOPLL). The A53 cores run at 1.2 GHz.
    - No NEON, no MMU (only an MPU), 32 KiB cache for instructions and 32 KiB for data, 128 KiB TCM for each core (from memory).
    - The RPU uses its own DDR port. It is not coherent with the A53 caches. Shared data needs uncached memory or cache operations on the A53 side.
  - Estimate: for scalar integer code, one R5F core does about one third to one quarter of the work of one A53 core. For the NEON code of the VU0 macro operations, the gap is larger.
  - The A53 cores have free time. In K267 the threads use about 2.7 of 4 cores: emulation 98 %, render 75 %, vector units 69 %, copy 18 %, SPU2 render 11.5 %.
  - The emulation thread runs alone on CPU 0 and waits only 15 ms in 30 s in the run queue (K217). Thus a free A53 core does not make it faster.
  - Candidates, one at a time:

    | Part | ms of each frame (K267) | Result for the R5F |
    |---|---:|---|
    | EE code (`gen::`) | 19.5 | No. It is serial, it uses NEON, and it is the limit |
    | IOP (interpreter, compiled blocks, kernel) | 3.0 | Not as in K258: one slice behind gave other pictures, and the user did not accept the mode. Possible with an exact protocol: the R5F runs the IOP job of the predicted slice and undoes it at a miss (H4). Plan and gates: `PLAN_PERFORMANCE.md` section 17 |
    | VIF1 dry run, GS queue, DMAC | 5.7 | No. They read the EE state at each access. Non-coherent memory adds a wait at each transfer |
    | SPU2 (`join`, `write`, `read`) | 1.0 | Not alone: the emulation thread waits for the SPU2 worker (K236), and a slower worker makes the wait longer. With the IOP on the RPU, the SPU2 accesses come from the IOP core and not from the emulation thread (section 17) |
    | SPU2 render worker, copy thread | Other threads | No. They do not use all of their core now. The emulation thread waits for the copy thread (0.85 ms, K276). A slower copy makes this wait longer |
    | Render thread (`gsfpga_gif_write`) | Other thread | No. The render ring has 0 producer stalls (K276). It is not a limit |

  - L2 cache: the 4 A53 cores share 1 MiB L2. The other threads load about 4.3 M lines each second (VIF 2.3 M, render 1.1 M, copy 0.9 M, K237). With 0.13 ms for each 1 M lines each second (K245), less traffic gives at most about 0.55 ms (Estimate). The R5F cannot do this work faster (see above).
  - Result: do not move EE work to the R5F. Work that can run in parallel to the emulation thread runs better on a free A53 core. The first version of this entry also rejected the IOP side. That was too strong: K190 and K191 show that the IOP and SPU2 time on the A53 comes from call overhead and cold caches, not from instructions. A dedicated R5F core keeps its caches. Section 17 of `PLAN_PERFORMANCE.md` gives the plan with three gates.
  - Correction after RP2 (K285): the R5F has no L2 cache. The IOP code does not fit into its caches, and the R5F needs 6 to 7 times the A53 time for the IOP instructions. The plan of section 17 stops at Gate 2.

- **K283 RP0: the R5F core 0 runs our firmware from the TCM. An A53 to R5F round trip through shared memory needs 0.94 µs, a DDR load of the R5F 132 to 138 ns** (2026-11-24, board, bitstream VU43, no game run, `PLAN_PERFORMANCE.md` section 17, step RP0).
  - Files: `firmware/recomp/dts/zcu106-rpu.dtso` (R5F cluster in split mode), `firmware/recomp/rpu/r0/` (firmware `start.S`, `main.c`, `link.ld`, layout `r0.h`, A53 program `r0host.c`, board script `r0run.sh`), `firmware/recomp/rpu/build.sh` (output `firmware/build/zcu106/rpu`).
  - The overlay goes in with configfs, without a new boot. The kernel then has `remoteproc1` (`ffe00000.r5f`, core 0) and `remoteproc0` (`ffe90000.r5f`, core 1). remoteproc loads `r0.elf` from the path in `/sys/module/firmware_class/parameters/path`. A firmware without a resource table is permitted ("no resource table found").
  - The firmware has no BSP: vector table at 0x0 (ATCM), stack and data in BTCM, MPU with 4 regions, caches on (SCTLR 0x00E7187D). The shared memory is the region `rproc_0_fw_image` (0x3ED00000), on both sides without cache.
  - Procedure on the board: `sh /var/tmp/hb/rpu/r0run.sh` (root). The log goes to `/var/tmp/hb/rpu/r0.log` in the NFS root. Stop the core after the test (`echo stop > /sys/class/remoteproc/remoteproc1/state`): the main loop reads the shared memory about 2 M times each second.
  - Results (board, one run):

    | Measurement | Value |
    |---|---|
    | R5F clock against the A53 clock | 499.9 MHz |
    | Round trip A53 to R5F to A53 (shared DDR without cache, 100000 times, board idle) | mean 939 ns, min 580 ns, max 30.3 µs |
    | One A53 read of the shared memory (no cache) | 108 ns |
    | R5F load chain, 16 KiB with cache | 5.0 clocks (10 ns) |
    | R5F load chain, 64 KiB and 256 KiB with cache | 98.8 ns and 137.8 ns |
    | R5F load chain, 128 KiB without cache | 131.7 ns |
    | R5F read of the GS ID register (PL, M_AXI_HPM1_FPD) | 185 ns, value 0x47530001 |
    | R5F copy of 32 KiB from DDR to BTCM | 226 MB/s with cache, 65.5 MB/s without cache |
    | A53 `DC CVAC` and `DC CIVAC` at EL0 (1 MiB) | permitted, 4.2 to 6.8 ns for each line |
    | Sampler of 6 GS and VU1 counters each 50000 clocks for 2 s | 19929 samples, 0 lost, period 49553 to 50426 clocks, 568 clocks for the 6 reads |

  - BL31 is in the OCM at 0xFFFEA000 (`firmware/build/zcu106/2025.2/boot/firmware/bl31.elf`). Thus 0xFFFC0000 to 0xFFFE9FFF (168 KiB) of the OCM is free.
  - TCM in split mode: 64 KiB ATCM and 64 KiB BTCM for each core (table `zynqmp_tcm_banks_split` of `xlnx_r5_remoteproc.c`, kernel 6.12).
  - NOT RUN: the coherence of the RPU with the A53 caches. Both sides used memory without cache. A cacheable A53 mapping of the shared memory needs memory in the kernel linear map (for example udmabuf).
  - Result: RP0 PASS. The DDR load time of the R5F is about the same as that of the A53 (142.5 ns, K245). A handover between the A53 and the R5F costs about 1 µs (board idle). With 289 borders in each fight frame (K284), one handover at each border costs about 0.27 ms of each frame.
  - The R5F copy is slow (226 MB/s). The R5F has no automatic prefetch. Large SIF transfers into the IOP memory need a DMA unit or `PLD` hints.

- **K284 RP1 (Gate 1): FAIL against the limit of 10 %. 15.0 % of the IOP borders come before the predicted end of the EE slice. Only 24 % of the borders give the predicted IOP target. The EE has no idle time in the fight** (2026-11-24, host x86-64, `PLAN_PERFORMANCE.md` section 17).
  - Run: fork branch `exp/r1-iop-spec` (`048d9ae`, counters with `PS2_IOP_SPEC_STATS=1`), `build/native-gow2/ps2run`, `PS2_THREADS=0 PS2_GS=cpu`, fight from `sbp/s8900.state` with `sbp/presses.txt` to frame 11200 (10 min 26 s). The counters are passive: to frame 9100 the EE cycles are 44731926984 with and without the variable.
  - Definitions: a border is a `sync_iop` with new EE time. The prediction is the end of the EE budget after the border before (`refill`, or the rest of the budget). The IOP target is (rest + EE cycles) / 8 (`iop::run`).
  - Counts for each frame, frames 9500 to 11200 (1700 frames):

    | Item | For each frame | Share |
    |---|---:|---:|
    | Borders with IOP time | 288.7 | 100 % |
    | Borders at the end of the budget (`preempt`) | 246.4 | 85.4 % |
    | Borders of the main loop after a return of the EE code (system calls) | 42.3 | 14.6 % |
    | Borders in the idle time of the EE (`idle`) | 0 | 0 % |
    | Borders before the prediction | 43.2 | 15.0 % |
    | Of them in the first quarter of the predicted slice | 31.2 | 10.8 % |
    | Borders at or after the prediction | 245.5 | 85.0 % |
    | Of them with the predicted IOP target | 69.7 | 24.1 % |
    | EE writes to the IOP state (`set_dma`, `set_reg`) | 1.1 | 0.4 % |
    | EE reads of the IOP state (`get_reg` 4, `packet_processed`) | 1.1 | 0.4 % |
    | Borders after which the EE gets an IOP output (packets, EE writes) | 3.1 | 1.1 % |

  - The EE passes the predicted end by 63 EE cycles on average (maximum 5686). Thus the IOP target is the predicted one at only 24 % of the borders.
  - IOP work: 118739 IOP cycles that ran for each frame. Of them 16.8 % are in chunks whose length the IOP target sets (the last chunk before a border, `kSlice` 512). 12.6 % are in such chunks at a border with another target than the prediction. 8.1 % are in jobs that end before the prediction.
  - `iop::run` is not the same for one long run and for two shorter runs: the length of the last chunk depends on the target, and the time over the target of a chunk is not carried. Thus the IOP job can run only up to about one chunk before the border without the real border. The rest must wait for the EE.
  - Gate 1 (limits of 17.5): misses less than 10 % of the borders: FAIL (15.0 %). IOP work in the idle time less than 20 %: PASS (0 %). The limit "10 % of the borders" was set before the measurement. It stays the gate.
  - Consequences for the protocol of section 17.3: the normal case "the job is complete at the border" does not occur. The job has a body without the target and a tail after the EE gives the border. An early border is a short job if the R5F has not passed it, else an undo. The EE must wait at each border for the tail and for the answer "no output", because only 3.1 borders in each frame have an output.
  - Model (Estimate): EE wait for each frame = 289 handovers × 0.94 µs (K283) = 0.27 ms, plus 13 % to 25 % of X, where X is the IOP time of the R5F for each frame. The gain is at most 4.0 ms (IOP 3.0 ms and SPU2 1.0 ms, K267), only in the part of the fight that the emulation thread sets (K276). The shares are IOP cycles, not time (K164). SPU2 ticks and IOP kernel jobs are not in these IOP cycles.

- **K285 RP2 (Gate 2): FAIL. The R5F needs 11.9 ms to 14.2 ms for the IOP instructions of a mean fight frame (A53: 2.0 ms) and 39 % to 52 % of a core for the SPU2. The R5F has no L2 cache, and the compiled IOP blocks have 0.9 MB to 1.2 MB of code** (2026-11-24, board, no game run, host x86-64 for the logs, `PLAN_PERFORMANCE.md` section 17).
  - Method: the fork branch `exp/rp2-iop-replay` (`f1c0764`, checked out for the build of RP2) records logs on x86 (`PS2_IOP_REC`, `PS2_SPU2_REC`, `PS2_THREADS=0 PS2_GS=cpu`, fight from `sbp/s8900.state`). An IOP log has the RAM at the start and each `execute` call with the CPU state, the RAM changes from outside, the hardware reads and the results of the HLE calls. An SPU2 log has the render state and, for each tick, the changes from outside and the input frames.
  - The replay (`host/iop_replay` of the fork) runs the interpreter of `cpu.cpp` (copy by `gen_interp.py`), the compiled IOP blocks of the game and `render_tick` of `spu2.cpp` (copy by `gen_spu2.py`). It does not run the HLE calls, the loop of `iop::run` and the kernel. Its time is E.
  - The same replay runs on x86, on the A53 (core 2, `iop_replay`, clang-18 `-O2 -mcpu=cortex-a53`, no PGO) and on R5F core 0 (`rp2.bin` at 0x70000000, command CALL of the RP0 firmware, GCC 13.3 `-O2`, `firmware/recomp/rpu/rp2/`). All replays are exact: the CPU state at each exit, the RAM hash at each frame and the 64 output samples of each SPU2 tick are equal to the log.
  - Procedure: `RP2_GAME=gow2 firmware/recomp/rpu/build.sh` (fork on the branch), then on the board `/var/tmp/hb/rpu/rp2/rp2run.sh <logs>`. The logs and the programs have game code: they stay in `firmware/build` and in the NFS root. The logs were deleted after the run.
  - Build error of the first run: with `-ffreestanding`, GCC made a call to `memcpy` for each load, store and code check (16982 calls). The R5F then needed 24.8 ms. The values below are without `-ffreestanding` (15 calls).
  - Results (board, the last run of each program on the log):

    | Log | Frames | IOP cycles or SPU2 ticks for each frame | A53 | R5F ARM code | R5F Thumb-2 code | R5F only the interpreter |
    |---|---|---:|---:|---:|---:|---:|
    | IOP, frames 10500 to 10559 (mean of the window, K284) | 60 | 121081 | 2.03 ms | 14.24 ms | 11.92 ms | 14.37 ms |
    | IOP, frames 10100 to 10149 (heaviest 100 frames of the window) | 50 | 176538 | 2.86 ms | 19.18 ms | 16.08 ms | 20.89 ms |
    | SPU2, frames 10500 to 10559 | 60 | 25 | 0.96 ms | 6.47 ms (39 % of 16.67 ms) | 6.60 ms | |
    | SPU2, frames 10100 to 10159 | 60 | 25 | 1.37 ms | 8.73 ms (52 % of 16.67 ms) | 8.96 ms | |

  - Only the interpreter on the A53: 4.22 ms (frames 10500) and 6.15 ms (frames 10100).
  - PMU of the R5F for each frame, IOP 10500 with the log records: ARM code 79 k instruction cache misses, 28 k data cache misses (about 11 k from the log), 3.3 M instructions. Thumb-2 code 56 k instruction cache misses, 3.5 M instructions. Only the interpreter: 0 instruction cache misses, 18 k data cache misses, 6.2 M instructions. SPU2 10500: 5 k data cache misses, 2.4 M instructions.
  - Causes: the blocks run 96.2 % of the IOP cycles, with 1205 KB of ARM code (890 KB Thumb-2). The R5F has 32 KiB of instruction cache and no L2 cache. A miss costs about 130 ns (K283). The A53 has 1 MiB L2 and needs 20 clocks for each IOP instruction.
  - Estimate of the best case: the hottest blocks with 60 KB of Thumb-2 code run 79.4 % of the IOP cycles (128 KB: 89.6 %). Without any cache miss, about 2.8 M instructions (without the log records) need about 5.7 ms at one instruction for each clock. H (not measured) is about 1.0 ms on the A53 (3.0 ms of K267 minus 2.0 ms). At the R5F factor of 5.9, E + H is then about 11.6 ms to 14.5 ms. NOT RUN: blocks in the TCM, a 32-bit budget, IOP registers in host registers.
  - Gate 2 (rule of 17.5): E = 11.9 ms (best measured variant) > 10 ms: FAIL. SPU2 condition (less than 50 % of R5F core 1): 52 % in the heavy window, thus FAIL by a small margin (one run, GCC against clang). The SPU2 render runs in real time on the R5F (39 % to 52 % of a core).
  - Result: the IOP does not move to the R5F cores. Line M13 stops. The SPU2 render alone on R5F core 1 is possible, but it gives no frame gain: the render thread is not on the critical path (K282). Another try needs a new IOP code generator for the R5F. That is a new decision of the user.

- **K286 The SPU2 render on an R5F core makes the fight slower: with the time of an R5F core for each tick, the emulation thread needs 4.6 ms to 6.1 ms more for each frame** (2026-11-24, board VU43, fight frames 9500 to 11200).
  - Question: does the SPU2 render on the A53 cost frame time? The render runs on the worker of `PS2_SPU2_THREAD=1`. Each SPU2 access of the emulation thread and each tick wait for the render of the tick before (`join`).
  - Program: `vu/ps2run-k286c` (fork branch `exp/spu2-render-off`, `31719c4`, units with the options of `vu/ps2run-p61t` but without the hot inline list, PGO with `gow2-fight-ir58.profdata`). The units without the list do not agree with the profile, thus this program is about 2.3 ms slower than `vu/ps2run-p61t`. Compare only the rows of the same program.
  - Switches of the branch: `PS2_SPU2_RENDER=0` (no render), `PS2_SPU2_STATS=1` (count of the ticks), `PS2_SPU2_PAD_US=N` (the worker ends a tick N µs after its start at the earliest, with a sleep). The R5F needs 259 µs to 349 µs for each tick (K285).
  - Board, `m13/spub.sh` and `m13/spuc.sh` (`sbp/gamen.sh`, the variables of K281). The values are the medians of 3 runs (`vu/ps2run-k286b`) and the means of 2 runs (`vu/ps2run-k286c`):

    | Program and switch | Frame | Emulation thread | EE cycles |
    |---|---:|---:|---|
    | `vu/ps2run-p61t` (reference) | 28.16 ms | 27.38 ms | 55545375724 |
    | `vu/ps2run-k286b`, render on the worker | 29.65 ms | 29.64 ms | 55545375724 |
    | `vu/ps2run-k286b`, `PS2_SPU2_RENDER=0` | 27.34 ms | 27.03 ms | 55545375926 |
    | `vu/ps2run-k286c`, render on the worker | 29.81 ms | 29.80 ms | 55545375724 |
    | `vu/ps2run-k286c`, `PS2_SPU2_PAD_US=260` | 34.37 ms | 34.35 ms | 55545375724 |
    | `vu/ps2run-k286c`, `PS2_SPU2_PAD_US=350` | 35.91 ms | 35.89 ms | 55545375724 |

  - `PS2_SPU2_STATS=1`: all 60000 ticks of the run rendered on the worker, none on the emulation thread.
  - Without the render, the emulation thread needs 2.6 ms less. This is not a gain that is available. The game takes a different path (other EE cycles, 11 lines `ERROR` of the IOP sound driver instead of 1), and the IOP runs on the emulation thread. A different processor also cannot make the render time zero.
  - With the time of an R5F core, the emulation thread waits at each `join`: +4.6 ms (260 µs) and +6.1 ms (350 µs). The EE cycles are equal, thus the path is the same. The sleep can end about 50 µs late (Estimate).
  - Result: with the present `join` protocol, the SPU2 render on an R5F core is a FAIL. A gain needs an SPU2 that does not wait for the render at each access. That change of the protocol was not examined. Line M13 stays stopped.

- **K287 An SPU2 protocol without a join at each access is exact, but it gives the emulation thread only about 0.18 ms for each frame: the join waits are 0.57 ms, the control part costs 0.39 ms** (2026-11-24, x86-64 and board VU43, fight frames 9500 to 11200).
  - Idea: the emulation thread keeps the control state of the voices itself (envelopes, volume sweeps, block addresses, ENDX, NAX). The worker (A53 or R5F) makes only the samples. Then the reads of the sound driver (ENVX, VOLX, NAX, ENDX) do not wait for the render. A queue of jobs alone does not help, because the ENVX reads wait for all jobs (K236).
  - Program: `vu/ps2run-k287` (fork branch `exp/spu2-split`, `45d2639`, build as in K286). `PS2_SPU2_STATS=1` measures the join waits for each call site. `PS2_SPU2_SHADOW=1` runs the control part of each tick on a copy of the voices before the render (`control_samples`: `render_samples` without samples, block headers only). `PS2_SPU2_SHADOW=2` also compares the copy with the voices after the render.
  - Exactness: 0 different voice states in 45000 compared ticks, on x86-64 and on the board. The EE cycles are 55545375724 in all runs.
  - Join waits (board, one run each, 2400 frames from the state of frame 8900). The calls and the waits are the numbers of the run without a pad. The times are for each frame:

    | Call site | Calls | Waits | Time, no pad | Time, 260 µs | Time, 350 µs |
    |---|---:|---:|---:|---:|---:|
    | Next tick | 60000 | 27565 | 0.375 ms | 3.82 ms | 4.98 ms |
    | Write | 251691 | 4912 | 0.125 ms | 0.89 ms | 1.15 ms |
    | Read of ENVX, VOLX, NAX or ENDX | 704824 | 5569 | 0.068 ms | 0.98 ms | 1.06 ms |
    | Other read, DMA | 9578 | 21 | 0.000 ms | 0.005 ms | 0.005 ms |
    | Sum (G) | | | 0.57 ms | 5.70 ms | 7.19 ms |

  - The emulation thread with the pad needs 4.82 ms (260 µs) and 6.33 ms (350 µs) more. The sum of the waits agrees, thus the count is complete.
  - Cost of the control part (C), 3 runs each in turn: emulation thread 29.75 ms without and 30.14 ms with `PS2_SPU2_SHADOW=1` (+0.39 ms, 15.6 µs for each tick). The copy of the voices is a part of it (Estimate: less than 0.05 ms).
  - Estimate of the protocol: without the joins the emulation thread gains at most G − C = 0.57 − 0.39 ≈ 0.18 ms for each frame. This is the same with the worker on the A53 or on the R5F. The R5F adds only free A53 time (the render, 1.0 ms to 1.4 ms of one A53 core for each frame, K285), not on the critical path.
  - Result: not built. The protocol needs a second copy of the state, a queue for the writes and the sample uploads, and a fall back to a join for DMA from the SPU2, for `ram()`, for `state()` and when `irq_possible` becomes true. That is much work for 0.6 % of the frame. Line M13 stays stopped.

- **K288 A rewrite of the VU1 programs cannot remove enough pairs for 20 ms: NOP pairs are 1.7 % of the pairs, and a new pairing of the upper and lower words gives at most 1.7 % inside the blocks** (2026-11-24, x86-64, fight frames 9700 to 9709 and 10500 to 10509).
  - Question: 50 pictures each second (20 ms) need VU1 below 20 ms. At 160 MHz and one pair for each clock, the 4.06 M pairs of a fight frame need at least 25.4 ms (K276). Thus VU1 must do about 28 % fewer pairs (at 0.935 pairs for each clock).
  - Record: a local branch of the fork, `PS2_THREADS=0 PS2_GS=cpu PS2_VU_INTERPRET=1 PS2_VU_PAIRS=<file>,<first frame>,10`, fight from `sbp/s8900.state`. The file has the code of each VU1 call and the address of each pair that ran. It contains game code: it stays in the scratch folder and was deleted after the evaluation.
  - Evaluation: `firmware/recomp/tools/vu1model/vu1pairs.py <file> 10 3 1`. The rules are in the head of the script.
  - Results for each frame:

    | Item | Frames 9700 to 9709 | Frames 10500 to 10509 (VU1-bound part) |
    |---|---:|---:|
    | Pairs | 3.453 M | 4.208 M |
    | NOP pairs (upper NOP and lower NOP) | 2.0 % | 1.7 % |
    | Only the upper word is NOP | 20.0 % | 23.2 % |
    | Only the lower word is NOP | 22.3 % | 16.6 % |
    | NOP pairs that a rewrite can remove (not in a delay slot, not before a flag word, no open DIV or EFU result) | 0.4 % | 0.4 % |
    | Cycle model without these NOP pairs | −0.3 % | −0.3 % |
    | Bound of a new pairing between the fixed pairs (no dependences, no latencies) | −1.7 % | −1.5 % |
    | The same bound with only the branches as block ends | −1.9 % | −1.7 % |
    | All words of each call packed without any rule (also across the passes of a loop) | −11.7 % | −13.7 % |

  - 4.208 M pairs agrees with the 4.06 M pairs of the board counters (K276). Thus the record has the same VU1 work as the board.
  - The half-empty pairs do not fit together: in a block, the upper-only pairs and the lower-only pairs are not in balance. The vertex loops have full upper slots (K203). The loose bound of −13.7 % needs a software pipeline across the passes of the loops. The ACC chains prevent it (K203).
  - Result: a rewrite of the VU1 programs gives about 0.3 % to 1.7 %. Even the loose bound gives VU1 at least 25.4 ms × 0.863 ≈ 21.9 ms, more than 20 ms. With one VU1 core at 160 MHz, 50 pictures each second are not possible in the fight. The VU1 side needs a second core (about +64 k LUTs, K277) or a much higher VU clock (about 215 MHz at one pair for each clock). Both are blocked on the XCZU7EV now.

- **K289 Area study A4: a second VU1 core does not fit together with the GS that 20 ms needs. About 47 k LUTs can become free, V1 needs about 69 k, V5 about 48 k, and a faster GS more** (2026-11-24, placed checkpoint of VU43, `PLAN_PERFORMANCE.md` section 18).
  - Report: `report_utilization -hierarchical -hierarchical_depth 14` of `design_1_wrapper_placed.dcp` (VU43, Vivado 2025.2, `systemd-run --user --scope -p MemoryMax=24G`). Copy: `firmware/build/zcu106/vu43/design_1_wrapper_utilization_hier_placed.rpt`.
  - VU43 has 180723 LUTs (78.4 %). The parts: `vu1_port` 40520 (`vu1_core` 36818), `gs_core` 99743, `gs_pcache` 18033, HDMI output and control about 18.3 k. VU23 did not route with 181951 LUTs (K209). Thus a new unit needs the same area free in other units.
  - Need: V1 (two cores with speculation) about +69 k LUTs, V5 (two threads) about +48 k, two cores without speculation about +39 k (not safe, K201). These values come from K202 and K230 with the core of VU43 (Estimate).
  - Free area: the HDMI output as a small encoder about 10 k to 12 k (change of the base design), COV2 8.9 k (+1.8 % GS clocks), texture unit of the pixel path about 8.2 k, second texture lane about 13.4 k, SU_FAST about 5.5 k (+1.8 %). Sum about 47 k, most of it costs GS clocks.
  - GS condition: in the first part of the fight the GS is busy for about 25.6 ms to 27.3 ms of each frame (K276). 20 ms needs 22 % to 27 % fewer GS clocks. The known large GS step G-P needs about +30 k LUTs (K202).
  - Result: the area of the XCZU7EV stops 50 pictures each second in the fight (BLOCKED). With one VU1 core the limit is about 25 ms (Estimate). No HDL change was made.

- **K290 Budget of the fight on VU43: the second part needs 29.3 ms and 4.22 M VU1 pairs for each frame. Thus one VU1 core at 160 MHz needs at least 26.4 ms there, and 25 ms (40 pictures each second) is not possible** (2026-11-24, board VU43, `vu/ps2run-p61t`).
  - Run: `m14/b290.sh` (`sbp/gamen.sh b290 vu/ps2run-p61t`, run variables of `h10/ab.sh` and `PS2_GS_FPGA_VERBOSE=1`). Frame 28.38 ms (the log costs about 0.2 ms), emulation thread 27.35 ms, EE cycles 55545375724.
  - The VU1 counters of `sbp/cnt.py` count in the GS clock (200 MHz), not in the VU clock. VU1_ACT is 99 % and VU1_RUN 96.4 % in the second part.

    | Part | Frames | Time between two vsyncs | Limit | Lower bound |
    |---|---|---:|---|---|
    | A | 9500 to 10300 | 27.42 ms | Emulation thread (27.35 ms for the window) | GS busy 90 % to 99 %, thus about 25.5 ms to 27.1 ms |
    | B | 10300 to 11200 | 29.28 ms | VU1: 143 M to 145 M pairs each second | 4.22 M pairs, at one pair for each VU clock 26.4 ms |

  - 4.22 M pairs for each frame agrees with the x86 record of K288 (4.208 M, frames 10500 to 10509). The value 4.06 M of K276 is a mean of the window, not of part B.
  - In part B, VU1 does 0.934 pairs for each VU clock while a program runs, and 3.6 % of the time has no program. Without stalls and gaps, part B needs 26.4 ms. A rewrite of the programs (K288, at most 1.7 %) gives about 25.9 ms.
  - The window floor is about (800 × 26.3 ms + 900 × 26.4 ms) / 1700 ≈ 26.4 ms, about 38 pictures each second (Estimate). The realistic target is 26.5 ms to 27 ms.
  - One clock for VU1 and the GS (question of the user): the clock crossing in `vu1_port` costs about 0.9 k LUTs (`u_cf` 375, `u_pf` 329, own logic 204). The 58 RAMB36 of the PATH1 FIFO stay. VU1 cannot run at 200 MHz (WNS −0.876 ns at 160 MHz, K281). The GS at 160 MHz needs 25 % more time, and part A is near the GS limit. VU1_XSTALL is 0 %, thus the latency of the crossing does not stop VU1. Result: no frame gain. Rejected.

- **K291 VU1 stalls in part B with the values of VU43: 7.1 % of the clocks. 4.8 % come from the latency 4 of the PS2 itself. The design adds about 1.6 %, and the time without a program is 3.6 %** (2026-11-24, x86-64 record, simulation).
  - Record: fork branch `exp/vu1-pairs`, `PS2_VU_STATE=<file>,2503,699,10300` (new fourth value: no record before this frame). `PS2_THREADS=0 PS2_GS=cpu PS2_VU_INTERPRET=1`, fight from `sbp/s8900.state` to frame 11300. EE cycles 55545375724. The file has game data: it stayed in the scratch folder and was deleted after the evaluation.
  - Simulation: `vu1_core_tb` (nvc, 73 s) with `EXACT=false LEAN=true LBYP=true LAT4 QFAST FLFAST EITER=3 LDFAST LHAZ FLNEXT RDY_PCT=100 TRACE=<file>`. 699 programs, 1521047 pairs in 1639985 clocks to the ends of the programs: 0.928 pairs for each clock (board in part B: 0.934). 2 errors: −0 in place of +0 in VF4 (K149).
  - Causes: `firmware/recomp/tools/vu1model/vu1stall.py <record> <trace>`. The letter of the testbench is exact, the finer cause is an Estimate from the last writer:

    | Cause | Clocks | Share of the clocks | Also on the PS2 |
    |---|---:|---:|---|
    | Upper word reads a VF lane of an upper word that is not complete | 48685 | 2.97 % | Yes: distance 4 clocks, the same as the PS2 |
    | Lower word reads a VF lane of an upper word that is not complete | 23854 | 1.46 % | Yes: distance 4 clocks |
    | Lower word after LQ (the lower unit is busy for one clock) | 14174 | 0.87 % | No |
    | Flag word | 7169 | 0.44 % | Partly |
    | MADD or MSUB after a word that writes ACC | 6034 | 0.37 % | Partly |
    | EFU busy (WAITP, next EFU word) | 5655 | 0.35 % | Yes |
    | Q not ready | 3861 | 0.24 % | Yes |
    | VF of a lower load | 3295 | 0.20 % | Partly |
    | Store or XGKICK while a packet goes out | 3249 | 0.20 % | No |
    | ILW, DIV and others | 865 | 0.05 % | — |

  - The VF waits have a distance of 4 clocks from the issue of the writer: 1 pair before with 3 clocks of wait, 2 pairs before with 2, 3 pairs before with 1. These waits are in the programs of the game. Only a float unit with 3 clocks removes them (about 44 k clocks, 2.7 %). At 160 MHz the unit with 4 clocks already has WNS −0.876 ns (K281). Thus this is not a candidate.
  - Candidates of the design: the time without a program (3.6 % of part B on the board, K290, mostly PASS, K280), LQ (0.87 %), flag words (0.44 %), stores during XGKICK (0.2 %).
  - New Estimate for part B: without the stalls of the design and without the time between the programs, VU1 needs about 26.4 ms / 0.95 ≈ 27.8 ms. The realistic window target is thus about 27.3 ms (Estimate).

- **K292 Pass buffer of `vu1_port` (`PB_LOG2`, Tcl `GS_VU_PB_LOG2=12`): a PASS packet starts while a VU1 program runs. Bitstream VU44: fight 28.17 to 28.11 ms, 8 of 8 pictures equal** (2026-11-24, simulation, route, board).
  - Before (K280): with `DOVL` a PASS command waited for the end of the program. Then the executor wrote the quadwords of the ring into the PATH1 FIFO, and the next RUN waited for this copy.
  - Change: the quadwords of a PASS command go into a FIFO of 4095 quadwords (`vu_sfifo`, block RAM) while the program runs. The buffer goes into the PATH1 FIFO after the end of the program and after its last XGKICK packet. A program that starts after the PASS command runs at once, but its PATH1 quadwords wait until the buffer is empty. Thus the order of the ring stays. States and rules: head of `vu1_port.vhd`.
  - Error in the first version: in the state B_D the output of the buffer can be empty for one clock after a write. Then the input of the PATH1 FIFO took a PATH1 quadword while `g_rdy` was 0, and the quadword came twice. Fix: in B_D only the buffer drives the input of the PATH1 FIFO.
  - `vu1_port_tb`: new end of the stream with ring packets while a program runs that sends its packet at the end, and a program that sends its packet at the start after ring packets. All configurations with and without `PB_LOG2` (3, 4, 5, 11, 12, related and not related clocks) PASS, 0 errors. Two mutations fail as required (no state B_H: 197 errors, no wait for the last XGKICK packet: 26 to 82 errors). The negative control fails.
  - `gs_top_core_tb` with `draw-vu1` (961 VU1 commands): DDR picture and display equal to the CPU GS without `DOVL`, with `VU_DOVL VU_FAST=127 VU_PB_LOG2=12` and with `VU_PB_LOG2=3`.
  - VU44 (VU43 values and `GS_VU_PB_LOG2=12`): md5 `11234f4b8594bc2e7a36381213740b8c`, 180684 LUTs, 296.5 of 312 BRAM tiles (VU43: 282). WNS −1.014 ns (GS clock), −0.814 ns (VU clock). It is a measurement bitstream.
  - Board (`m14/v44.sh`, 3 runs each in turn): `vu/ps2run-p61t` 28.12, 28.09 and 28.10 ms (VU43: 28.14 to 28.20 ms), `vu/ps2run-p60h` 28.18 to 28.19 ms (VU43: 28.24 to 28.25 ms). EE cycles 55545375724, 8 of 8 pictures equal to `sbp/f_q17`.
  - Counters in part B: VU1_RUN 97.0 % to 97.2 % of the time, pairs each second 145.1 M to 145.4 M (+0.2 %). The Estimate of K280 (about 0.15 ms in the window) was too high: most PASS packets do not come between two programs that follow each other at once, and a RUN after a large IMAGE packet waits at its first XGKICK.
- **K294 With the US image the emulation thread is the limit in the two parts of the fight. The intro video needs 48.3 ms for each frame, and the IPU emulation is the largest part** (2026-12-05, board VU44, `vu/ps2run-p61t`, `m15/base1.sh`, `m15/pfmv.sh`).
  - Runs (`m15/win.sh`, one run each, `PS2_EE_SCALE=1`, no display):

    | Window | Frame | Emulation thread | Vector units | Render |
    |---|---:|---:|---:|---:|
    | Fight part A, frames 9500 to 10300 | 27.18 ms | 26.97 ms | 20.97 ms | 18.41 ms |
    | Fight part B, frames 10300 to 11200 | 27.11 ms | 27.01 ms | 20.73 ms | 19.30 ms |
    | Intro video from the boot (cross at frames 400 and 500), frames 1500 to 3300 | 48.33 ms | 48.30 ms | 0.43 ms | 0.89 ms |

  - Part B needs 27.1 ms, and the emulation thread sets the frame. Thus the budget of section 19 of `PLAN_PERFORMANCE.md` is not true for this workload. A faster VU1 gives no frame gain now.
  - The stops of the intro video in the live run come from the emulation thread, not from the GS or VU1 (K225 is about the cutscene after the video). The GS and VU1 have almost no work in the video.
  - PMU samples of the video (`vb/perfsamp`, 30 s from 45 s, 2000 Hz, 66998 samples, `m15/pfmv.samp`), emulation thread:

    | Area | Share |
    |---|---:|
    | IPU: `peek` 19.8 %, `decode_macroblock` 9.4 %, `convert` 6.1 %, `step` 3.2 %, `read32` 1.2 %, `vector` insert 1.1 % | 40.8 % |
    | DMAC and the IPU channels (`run_chain`, `ipu_push`, `ipu_pull`, `ipu_push_many`) | 7.4 % |
    | EE code of the units `006B`, `006C` and `006C_slow` (guest addresses 0x002AC000 to 0x002B3FFF) | 30.3 % |
    | Other EE code and the slow memory access functions | about 12 % |

  - The units `006B` and `006C` hold the MPEG library of the game. The disassembly shows 14 short loops that wait for the IPU busy bit (bit 31 of 0x10002010 or 0x10002004) or for the end of the DMA channel 9 to the scratchpad (bit 8 of 0x1000D400). The loops read IO registers, thus they run in the slow function `unit_006C_slow` (5.3 % of the samples), together with `slow_ld32` (1.1 %) and `ipu::read32` (1.2 %). The hot functions `006B` and `006C` (25 %) do the other work of the library. It also shows loops with MMI instructions that move the decoded pixels. The share of each loop is not known.
  - The IPU code of the fork had an AVX2 path for the colour conversion, but no NEON path. Thus the board used the scalar code (NEON path: K295).
  - The other threads have almost no work in the video: SPU2 render 6595 samples, the render thread 1121 samples (emulation thread 58432).
- **K295 Reproducible board build of the US units with a profile of the fight and the video, and a NEON colour conversion of the IPU: the intro video needs 37.4 ms in place of 48.4 ms. The fight is 0.16 ms slower than `p61t`** (2026-12-05, board VU44, fork `fc1eeea` and `94795a6`, `m15/us1.sh`, `m15/us1n.sh`, `m15/us2.sh`, `m15/us3.sh`).
  - Cause: the IR profile of `p61t` (`gow2-fight-ir58.profdata`) has only the fight. All IPU functions had the count 0, thus clang compiled them as cold code. The build tree and the `--hot-inline` list of `p61t` are lost.
  - Build: `firmware/recomp/scripts/gow2-board-build.sh <units> <build dir> gen|use [profile]`. The units, the profiles and the build dirs are in `firmware/build/zcu106/recomp/gow2-us/` (game data, not in a repository).

    | Units | eerecomp options of the US ELF `SCUS_974.81` |
    |---|---|
    | `gen0` | `--hot-split --guard-groups --group-base --defer-high` |
    | `gen1` | the same and `--hot-inline all` |

  - Profile runs with the instrumented build (`m15/pgo1.sh`, `m15/pgo2.sh`): the fight from `sbp/s8900.state` and the intro video from the boot. `llvm-profdata-18 merge` makes one profile. An IR profile of `gen0` does not agree with `gen1` (hash mismatch in 104 functions). Thus each unit set needs its own profile.
  - NEON colour conversion (`convert_block_neon`) and `bits_at` with one load. Test `ps2iputest`: 0 of 200000 random blocks differ from the plain version (x86-64 AVX2 and AArch64 under qemu).
  - Board, video from the boot (frames 1500 to 3300) and fight (frames 9500 to 11200):

    | Program | Units, profile | Video | Fight |
    |---|---|---:|---:|
    | `vu/ps2run-p61t` | old units, fight only | 48.44 ms | 27.01 ms to 27.22 ms (8 runs, 7 of them 27.01 ms to 27.05 ms) |
    | `vu/ps2run-us1f` | `gen0`, fight only | 41.27 ms | 27.28 ms, 27.30 ms |
    | `vu/ps2run-us1v` | `gen0`, fight and video | 38.33 ms, 38.29 ms | 27.31 ms, 27.30 ms |
    | `vu/ps2run-us1n` | `gen0`, fight and video, NEON | 37.38 ms, 37.37 ms | 27.29 ms to 27.42 ms |
    | `vu/ps2run-us2n` | `gen1`, fight and video, NEON | 37.44 ms | 27.19 ms to 27.21 ms (6 runs) |
    | `vu/ps2run-us3w` | `gen1`, fight 4 times and video, NEON | 36.48 ms | 27.23 ms to 27.25 ms |
    | `vu/ps2run-us3f` | `gen1`, fight only, NEON | 40.77 ms | 27.19 ms to 27.21 ms |

  - Checks: EE cycles 16714792837 (video) and 55545314400 (fight) in all runs. `us1n`: 6 of 6 video pictures (frames 1800 to 3300) equal to the host CPU GS with the FIXED variables (`gow2-us/vref`). `us2n`: 8 of 8 fight pictures equal to `sbp/f_us44a`.
  - The weight of the fight in the profile does not change the fight time. The difference of 0.16 ms to `p61t` comes from the units or the lost `--hot-inline` list, not from the video part of the profile.
  - Rule: make a new profile for each change of the units, with the fight and the video. Keep the profiles out of the scratch folder.
- **K296 Code prefetch by a helper thread (C1): a load on another core brings a code line into the shared L2, but a keeper thread makes the fight slower. Stopped** (2026-12-05, board VU44, `vu/ps2run-p61t`, `m15/pl1i.sh`, `m15/kab.sh`, `m15/kab2.sh`).
  - Gate (a), board benchmark `xcore` (scratch): 4096 random code lines in 64 MiB, after 16 MiB of other loads. Time for each call on core 0 (core 2 gives the same values):

    | Case | Time for each call |
    |---|---:|
    | Cold (line not in L2) | 237 ns to 247 ns |
    | `prfm pldl2keep` on the same core before the calls | 61 ns |
    | `ldr` of the line on core 1 before the calls | 61 ns to 64 ns |
    | The same calls again (L1) | 52 ns |

    Result: a data load on another core puts the code line into the shared L2. The gate passes.
  - PMU samples of the fight on the event L1I refill (raw event 0x01, one sample for each 500 events, 30 s): the emulation thread has 30980 different code lines. The 4096 most frequent lines (256 KiB) have 66 % of the samples, 8192 lines 81 %, 16384 lines 93 %.
  - Test `keeper` (scratch): a thread on CPU 3 maps the program file and reads one word of each of the listed lines in a loop. Fight, frames 9500 to 11200:

    | Keeper | Pause between passes | Frame | Emulation thread |
    |---|---|---:|---:|
    | None (4 runs) | | 27.01 ms to 27.03 ms | 26.89 ms to 26.91 ms |
    | 4096 lines | None | 30.19 ms, 30.19 ms | 30.12 ms |
    | 8192 lines | None | 30.76 ms, 30.79 ms | 30.71 ms to 30.73 ms |
    | 4096 lines | 1 ms | 28.14 ms | 28.12 ms |
    | 4096 lines | 3 ms | 27.88 ms | 27.86 ms |
    | 8192 lines | 1 ms | 28.98 ms | 28.96 ms |

  - The keeper makes the emulation thread slower in all cases. Possible cause (not measured): the keeper adds L2 and DDR traffic, and most of its lines are already in the L2 when the emulation thread needs them. There is no free core: CPU 2 has the emulation thread, CPU 3 has the vector-unit thread (about 50 %), and CPU 0 and CPU 1 have the other threads.
  - Rule: do not use a helper thread to keep code in the L2. A prefetch must know the next code lines in time (an order of units for each frame), and this is a different design.

- **K297 Spin skip for the wait loops of the MPEG library (I3): the loops are short. The gain is near zero, and the board video is 0.5 ms slower. Stopped** (2026-12-05, host x86-64, board VU44, `m15/us4s.sh`).
  - The ELF has 17 short loops in 0x002AC000 to 0x002B3FFF that read one IO register and branch back: IPU_CTRL (0x10002010) and IPU_CMD (0x10002004) with the busy bit, bit 8 of the CHCR of the DMA channel 9 (0x1000D400), and one word.
  - The fork has a generic spin skip (`hw.cpp`, `spin_watch`) for INTC_STAT and the GS CSR. Test change: a short way in `slow_ld32` for the IPU registers and the DMA CHCR with `spin_watch`. Without the short way, `resolve` increments `g_slow_seq` at each access, and `spin_watch` never sees a fixed point.
  - Host count, intro video from the boot to frame 2400 (temporary counter, not in the fork):

    | Register | Reads | Reads with the same value as the read before | Longest run |
    |---|---:|---:|---:|
    | 0x10002010 IPU_CTRL | 6124492 | 2856143 | 8082 |
    | 0x10002020 IPU_BP | 2741514 | 0 | 0 |
    | 0x1000D400 CHCR channel 9 | 554085 | 0 | 0 |
    | Other DMA channels | less than 8000 each | | |

  - Result: about 1500 repeated reads for each video frame. At 9 EE cycles for each pass, this is about 0.2 % of the EE cycles. The host time is less than 0.1 ms for each frame. Thus the 6 % of `unit_006C_slow` is the work of the library, not a wait.
  - The skip did not start in the host run and in the board runs (skipped cycles 16984744, the same value as without the change). The cause was not examined.
  - Board (`vu/ps2run-us4s` against `vu/ps2run-us2n`, 2 runs each in turn): video 37.92 ms and 37.97 ms against 37.46 ms and 37.48 ms. Fight 27.25 ms and 27.20 ms against 27.20 ms and 27.20 ms. The profile of `slow_ld32` did not agree with the changed function (hash mismatch). EE cycles equal, 6 of 6 video pictures equal on the host.
  - Rule: the host build `build/native-gow2` links the prebuilt library `build/runtime-native-1912897486/libps2runtime.a` (`PS2_RUNTIME_LIB`). After a change of the runtime, build this library first (`ninja -C build/runtime-native-1912897486 ps2runtime`). Else the host run uses the old runtime.

- **K298 IPU on a worker core (I2): the game gives the IPU about 5000 small commands for each video frame and reads each result at once. A worker can overlap at most 15 % of the IPU time. Stopped** (2026-12-05, host x86-64, temporary probe, not in the fork).
  - Probe: the host time of each `ipu::step` call, and the host time until the next point where the EE can see a result of the IPU: `preempt` (interrupt delivery), an IO access (`resolve` and the IPU short ways in `memory.cpp`) or a system call. Bound of the overlap for each step: the smaller of the two times. Intro video from the boot, frames 1500 to 2400:

    | Value | All slow accesses are sync points | Only IO accesses are sync points |
    |---|---:|---:|
    | IPU time | 1.089 s | 1.085 s |
    | Steps (each one followed by a sync point) | 4549196 | 4549196 |
    | Sum of the times to the next sync point | 0.206 s | 0.201 s |
    | Bound of the overlap | 0.164 s (15 %) | 0.162 s (15 %) |

  - IPU commands of the run (frames 0 to 2400): VDEC 2223618, FDEC 1862246, BDEC 489229, CSC 1008, others less than 2000. The MPEG library of the game decodes the macroblock headers with VDEC and FDEC, one symbol for each command, and reads the result at once.
  - Result: a sync point comes about 45 ns after each step on average. A handoff to another core costs more than the gain: 5000 handoffs for each frame, and the bound on the board is about 15 % of the IPU part (about 2 ms).
  - Rule: make the IPU faster on the emulation thread (I1). A useful target is the cost of each small command (VDEC, FDEC): about 4100 of them for each video frame.

- **K299 IPU input with zero bytes behind the end and a byte copy for CSC (step 2 of I1): the intro video needs 31.7 ms in place of 37.4 ms** (2026-12-05, host x86-64, board VU44, fork `64f769e`, `m15/us5.sh`, `m15/us6.sh`).
  - Line profile (`-gline-tables-only`, `vu/ps2run-us2g`, `m15/pfmv3.samp`): the byte loop of `bits_at` (the case with less than 8 bytes to the end of the input) had about 10 % of the emulation thread, and `bits_at` in total about 12 %. The IPU FIFO holds at most 128 bytes (`kFifoBytes`), thus the read position is often near the end of the input.
  - Change in `ipu.cpp`:
    - The class `Input` replaces the `std::vector` `g_in`. Its storage always has 8 zero bytes behind the input. Thus `bits_at` and `window` read 8 bytes with one load at each position inside the input. The bytes behind the end read as zero, the same as with the loop.
    - CSC copies the 384 bytes of a macroblock with one `memcpy` when the read position is on a byte boundary and the input has the bytes.
    - The methods of `Input` are always inline. This is not necessary (K300).
  - Tests: `ps2iputest` PASS. Host: EE cycles 16714792837 and 6 of 6 video pictures equal to `gow2-us/vref`.
  - Board (video frames 1500 to 3300, fight frames 9500 to 11200, runs in turn):

    | Program | Change | Video | Fight |
    |---|---|---:|---:|
    | `vu/ps2run-p61t` | old base | | 27.03 ms to 27.08 ms |
    | `vu/ps2run-us2n` | K295 | 37.41 ms to 37.48 ms | 27.24 ms to 27.27 ms |
    | `vu/ps2run-us5b` | this change, old profile `us2v` (K300): `read32`, `write32`, `step`, `commit`, `reset` and `state` without profile | 31.83 ms to 31.98 ms | 27.27 ms, 27.28 ms, 27.28 ms |
    | `vu/ps2run-us6b` | this change, always inline, own profile `us6v` | 31.71 ms, 31.74 ms | 27.22 ms, 27.24 ms, 27.25 ms |

  - Checks: `us5b` and `us6b` each 6 of 6 video pictures and 8 of 8 fight pictures equal (`sbp/f_us44a`). EE cycles 16714792837 and 55545314400.
  - PMU samples of the video with `us6b` (`m15/pfmv4.samp`, 58368 samples of the emulation thread): IPU (`write32` with the inlined decoder) 26.1 %, `ipu::read32` 1.8 %, EE code of the MPEG library (`unit_006C`, `unit_006B`, `unit_006C_slow`) 39.9 %, DMAC (`run_chain`, `ipu_push_many`, `ipu_pull`) 8.1 %. The IPU lines are flat now: IDCT about 6 %, colour conversion about 5 %, coefficient decoder about 3 %.

- **K300 `gow2-board-build.sh` kept the old profile in a build dir that it configured a second time. Fixed with `cmake --fresh`** (2026-12-05, host).
  - Cause: the toolchain file puts the PGO flags (`-fprofile-instr-use=<file>`) into `CMAKE_CXX_FLAGS_INIT`. CMake uses this value only at the first configuration of a build dir and then keeps `CMAKE_CXX_FLAGS` in the cache. A new `-DRECOMP_PGO_USE` changes nothing.
  - Effect: `vu/ps2run-us5b` (K299) used the profile `us2v` of the build dir of the first try. The test program with NEON MMI functions used the profile `us6v`. Both had hash mismatches in the functions that the change touched. The first explanation (the pre-inliner of the instrumented build) was wrong.
  - The other programs of K295, K297 and K299 came from new build dirs and used the correct profile: `us1f`, `us1v`, `us1n`, `us2n`, `us3w`, `us3f`, `us4s` and `us6b`.
  - Fix: the script configures with `cmake --fresh`. Check: `ninja -C <build dir> -t commands ps2run | grep profile-instr-use` shows the profile, and `grep -c "hash mismatch" <build dir>/ninja.log` gives 0.
  - Rule: after each build with a profile, count the hash mismatches in `ninja.log`. More than a few means a wrong profile or a profile of other code.

- **K301 MMI interleave and pack operations as vector shuffles (step 1 of the MPEG library): the intro video needs 31.07 ms in place of 31.78 ms** (2026-12-05, board VU44, fork `985d26d`, `m15/us7.sh`).
  - Line profile of the video with `us6b` (`m15/pfmv4.samp`, the units mapped to the PS2 labels with `-gline-tables-only`): the EE code of the MPEG library is flat. The hottest label has 2.4 % of the emulation thread. The MMI helpers of `mmi.hpp` have 5.8 %: `pextlb` 1.9 %, `pextub` 1.0 %, `paddh` 0.7 %, `ppacb` 0.4 %. The memory helpers of `memory.hpp` (`fast_ok`, `load`, `store`, `hld128`) have about 6.4 %.
  - Cause: on AArch64 the lane loops of `PS2_LANES` give `ST2` for `pextlb` (an interleaved store, and the next 128-bit load of the register waits for it) and a loop of 32 byte loads and stores for `ppacb`. `paddh` and `pmaxh` already give one vector instruction.
  - Change in `mmi.hpp` (AArch64 with clang): `pextlw`, `pextuw`, `pextlh`, `pextuh`, `pextlb`, `pextub`, `ppacw`, `ppach`, `ppacb`, `pinth` and `pinteh` are a `__builtin_shufflevector` of the two registers. An empty `asm` statement keeps the result in a register, else LLVM makes `ZIP1` and the store one `ST2` again. Each operation is now one `ZIP`, `UZP` or `TRN` instruction and one `STR Q`.
  - Test `ps2mmitest` (new): the 11 operations against the lane formulas, 20000 random register pairs each, also with the destination equal to a source. 0 of 660000 checks differ (AArch64 under qemu and x86-64).
  - Board, profile `us7v` of this code (0 hash mismatches, K300):

    | Program | Video, 2 runs | Fight, 3 runs |
    |---|---:|---:|
    | `vu/ps2run-us6b` | 31.80 ms, 31.77 ms | 27.23 ms, 27.23 ms, 27.23 ms |
    | `vu/ps2run-us7b` | 31.07 ms, 31.06 ms | 27.23 ms, 27.23 ms, 27.22 ms |

  - Checks: 6 of 6 video pictures and 8 of 8 fight pictures equal, EE cycles 16714792837 and 55545314400.

- **K302 MMI shifts by an immediate and QFSRV as vector instructions: no gain** (2026-12-05, board VU44, `m15/us8.sh`, not committed).
  - `psllh`, `psrlh`, `psrah`, `psllw`, `psrlw` and `psraw` wrote each lane into the destination. With the destination equal to the source, clang made 8 scalar loads, shifts and stores. A local result gives one `USHR` or `SSHR`. `qfsrv` stored two quadwords on the stack and loaded one across both. One `TBL` over the two registers replaces this.
  - Board, `vu/ps2run-us8b` (profile `us8v`) against `us7b`: video 31.02 ms and 30.98 ms against 31.01 ms and 31.06 ms. Fight 27.25 ms (3 runs) against 27.22 ms to 27.23 ms.
  - Result: no gain in the video, the fight 0.03 ms slower. We do not keep the change of `mmi.hpp`. The test `ps2mmitest` now also checks the shifts and `qfsrv` (1540000 checks, PASS).
- **K303 IDCT and DCT tables of the IPU: the intro video needs 30.25 ms in place of 31.08 ms** (2026-12-05, board VU44, `m15/us9.sh`).
  - Line profile of the video with `us8l` (`m15/pfmv5.samp`, emulation thread): `idct` 8.1 %, `convert_block_neon` 7.5 %, `decode_block` 4.6 %. In `idct`: the second pass 3.8 %, the rounding 1.1 %, the search for non-zero coefficients 1.1 %. In `decode_block`: the load of the DCT table entry 1.9 %.
  - The DCT tables had 65536 entries of 4 bytes (256 KB each). Each code reads the entry at the next 16 bits of the input, thus at an almost random position. The L1 data cache of the A53 has 32 KB.
  - Changes in `ipu.cpp`:
    1. Two-level DCT table: 1024 entries for the first 10 bits, and 64 entries for each prefix of a longer code (only the codes with six leading zero bits). `DctLookup::at` gives for each index the entry of the flat table.
    2. `idct`: cos(0) is exactly 1. Thus a block with only row 0 has eight equal output rows, and a block with only coefficients of column 0 has constant output rows. The sums for these shapes are the same sums in the same order. The histogram of the video: 10 % of the blocks only row 0, 12 % only column 0.
    3. `idct`: the rounding uses `FCVTMS` (floor and conversion in one instruction) and a narrow to 16 bits. The search for non-zero coefficients has no branch.
  - Tests (`ps2iputest`, AArch64 under qemu and x86-64): 0 of 200000 random blocks differ from the plain 8 x 8 x 8 sums. 0 of 131072 table entries differ from the flat tables. A changed factor in the column 0 path gives FAIL (122 blocks).
  - Board, `vu/ps2run-us9b` (profile `us9v`) against `us7b`: video 30.25 ms and 30.26 ms against 31.08 ms and 31.08 ms. Fight 27.30 ms to 27.32 ms against 27.29 ms to 27.34 ms. Pictures 6 of 6 and 8 of 8 equal, EE cycles equal.
  - A pair of rows y and 7 - y cannot share the products: the table values are not exactly symmetric (26 of 32 pairs differ in the last bits).
- **K304 Colour conversion of the IPU with 16-bit products and VST4: the intro video needs 28.74 ms in place of 30.28 ms** (2026-12-05, board VU44, `m15/usa.sh`).
  - The old NEON version (K295) calculated 4 pixels in each vector with 32-bit values and assembled the RGBA words with shifts and OR operations.
  - New version: one row of 16 pixels at a time. The chroma terms are `VMLAL` of 16-bit values for the 8 chroma samples, and a zip doubles them. The luma product is `VMULL` of 16-bit values. `VQSHRUN` and `VQMOVN` do the shift by 7 and the limit to 0 to 255. One `VST4` writes 16 RGB32 pixels. The thresholds have 9 bits: a value above 255 is true for all pixels.
  - Test `ps2iputest` (AArch64 under qemu): 0 of 200000 random blocks differ from the plain version, thresholds 0 to 299. Without the special case for a threshold above 255: FAIL (26899 blocks).
  - Board, `vu/ps2run-usab` (profile `usav`) against `us9b`: video 28.72 ms and 28.77 ms against 30.29 ms and 30.28 ms. Fight 27.29 ms to 27.32 ms against 27.31 ms to 27.32 ms. Pictures 6 of 6 and 8 of 8 equal, EE cycles equal.
  - Profile `m15/pfmv6.samp` (`usal`): `convert_block_neon` 2.2 % in place of 7.5 %.
- **K305 toSPR and fromSPR as one copy: the intro video needs 27.95 ms in place of 28.68 ms** (2026-12-05, board VU44, `m15/usb.sh`).
  - The MPEG library copies each macroblock between main memory and the scratchpad with DMA channels 8 and 9. `deliver` copied the data of channel 9 quadword by quadword into a buffer (each with `source()` and its VU window check) and then quadword by quadword into the scratchpad. `spr_to_ram` called `target()` and `watch_span` for each quadword.
  - Change in `dmac.cpp`: a range in main memory below 32 MB (thus not the VU window and not a mirror) and a range in the scratchpad without a wrap is one `memcpy`. `spr_to_ram` does this only without MFIFO and without a watch. Else the old loop.
  - Host: 6 of 6 video pictures equal, EE cycles 16714792837.
  - Board, `vu/ps2run-usbb` (profile `usbv`) against `usab`: video 27.96 ms and 27.95 ms against 28.71 ms and 28.65 ms. Fight 27.23 ms to 27.29 ms against 27.30 ms to 27.37 ms. Pictures 6 of 6 and 8 of 8 equal, EE cycles equal.

- **K306 IPU input without a vector insert: the intro video needs 27.30 ms in place of 27.99 ms** (2026-12-05, board VU44, `m15/usc.sh`).
  - Profile `m15/pfmv6.samp` (`usal`): 6.3 % of the emulation thread is in the C library (`memcpy`, `memmove`). The callers (link register): the GS queue (`queue.cpp`, `put`) 1122 samples, `Input::append` 822, `ipu_push_many` 469, `emit_raw16` 197, the zero fill of `g_out.resize` 172.
  - `Input::append` added each quadword from the DMA with `vector::insert` before the kPad zero bytes. That is a `memmove` of the zero bytes and a `memcpy` of the data, two library calls for 16 bytes.
  - Change in `ipu.cpp`: the storage of `Input` is larger than the input (start 4096 bytes, doubled when necessary). `append` copies the bytes and writes the kPad zero bytes again. `drop_front` moves the input and the zero bytes with one `memmove`.
  - Host: 6 of 6 video pictures equal, EE cycles 16714792837.
  - Board, `vu/ps2run-uscb` (profile `uscv`) against `usbb`: video 27.26 ms and 27.35 ms against 27.97 ms and 28.01 ms. Fight 27.25 ms to 27.39 ms against 27.25 ms to 27.58 ms. Pictures 6 of 6 and 8 of 8 equal, EE cycles equal. The fight starts from `sbp/s8900.state`, thus the state load of the new storage works.

- **K307 The preemption check of a back edge leaves the hot function (`eerecomp --preempt-exit`): video 27.27 ms to 26.80 ms, fight 27.27 ms to 27.21 ms** (2026-12-05, board VU44, `m15/usd.sh`, fork `65b5559`).
  - Line profile `m15/pfmv6.samp`: the EE units of the MPEG library have 30 % of the emulation thread, the memory helpers and `set32` 17.6 %. The A64 code of the hot loop `L_002AFE60` (`unit_006B`) loaded `c.r[6]`, `c.r[8]`, `c.r[9]` and the budget in each pass, although the loop does not change them.
  - Compile test of the unit (no board): without the call `preempt(c)` on the back edge the loop has 5 loads in place of 8 (only the loads of the guest memory). Without the guest stores also there is almost no change. Thus the cause is the call: it gets the Cpu, and the compiler must expect a change of each register. The stores of the guest memory through integer addresses are not the cause.
  - Change (fork, option `--preempt-exit`, needs `--hot-split`): the check `if (c.budget < 0 && preempt(c)) { ... } goto L;` of a back edge in a hot function becomes a tail call to `<unit>_pre` when the budget is below 0. That function calls `preempt` and goes back to the hot function at the entry of the label. The address for `kUnwind` goes to a static variable, not to `c.pc`. A guest handler that `preempt` runs (`run_guest`) saves and restores the registers and the pc.
  - GoW2: all 4611 back edges of the 118 hot functions have a label with an entry. The hot functions have 62 calls of `preempt` in place of 4688 (objdump, the rest are back edges to other units).
  - The units of the generator (`gow2-us/gen3`) are equal to the units of the prototype script (`gen2`), thus the profile `usdv` and the measurement apply to the generator.
  - Board, `vu/ps2run-usdb` (profile `usdv`) against `uscb`: video 26.71 ms and 26.88 ms against 27.28 ms and 27.25 ms. Fight (4 runs each, in turn) 27.20 ms to 27.22 ms against 27.26 ms to 27.28 ms. Pictures 6 of 6 and 8 of 8 equal, EE cycles equal.
  - Test `tests/codegen_preempt_exit.py` (new, PASS): a loop, the exit with and without `--local-budget`, the slow function does not change.

- **K308 Line profile with `--preempt-exit`, and the budget in a local variable (`--local-budget`) again: video 26.75 ms to 26.43 ms, fight 27.18 ms to 27.10 ms** (2026-12-06, board VU44, `m15/pfm7.sh`, `m15/pgoe.sh`, `m15/ue.sh`).
  - Line profile of `vu/ps2run-usdl` (the units and the profile of `usdb`, `-gline-tables-only`), emulation thread. The `.text` of `usdl` is equal to the build dir `gow2-us/b-usd` (`llvm-objcopy-18`, md5), not to `vu/ps2run-usdb`: the fork of that build has the generator change, thus `recomp/codegen.cpp` in ps2run adds 1.8 MB. With the samples `usdl` needed 28.76 ms (video) and 27.92 ms (fight). Fight (`m15/pfm7f.samp`, 58409 samples):

    | Area | Share |
    |---|---:|
    | EE units | 63.4 % |
    | IOP | 13.7 % |
    | VIF1 | 9.7 % |
    | GS queue | 3.7 % |
    | SPU2 | 3.3 % |
    | C library | 2.2 % |
    | DMAC | 1.7 % |

  - Lines of the EE units in the fight (the line of the unit, share of the emulation thread): VU0 macro operations 15.1 %, guest loads 12.8 %, FPU operations 7.6 %, `c.budget -= n` 5.7 %, integer operations 5.8 %, guest stores 3.7 %. The hottest guest label has 1.1 %.
  - Video (`m15/pfm7v.samp`, 58368 samples): EE units 53.2 %, IPU 23.1 %, DMAC 7.0 %, C library 5.5 %. Clang puts one copy of the hot function `unit_006B` into itself at the call of the entry 116 (`0x002AFF7C`). Thus 9.2 % of the samples have that call line as the outer line.
  - Cause: the units `gen0`, `gen1` and `gen3` (K295, K307) do not have `--local-budget`, but the units of `p58d` and `p61t` had it. Thus `gen4` puts back an option that was lost with the US units. This can be a part of the 0.16 ms of K295. Each block of `gen3` loads `c.budget`, subtracts its cost and stores it. K259 gave 0.16 ms with the loops that then had the call of `preempt`. A build with `--local-budget` and without `--preempt-exit` was not made, thus the effect of the two options together is not known.
  - Units `gow2-us/gen4`: the options of `gen3` and `--local-budget` (`eerecomp` of fork `65b5559`, log `gen4.log`). The other files (`iop_blocks.cpp`, the VU1 programs) are copies from `gen3`. A new run of the `gen3` command gives the same units as `gen3`.
  - New IR profile `gow2-us/prof/uev.profdata` (fight and video, `m15/pgoe.sh`). Program `vu/ps2run-ueb` (build dir `gow2-us/b-ue`, fork `65b5559` with the generator in ps2run as in `b-usd`), no profile warnings.
  - Board, `ueb` against `usdb` (in turn): video 26.44 ms and 26.42 ms against 26.79 ms and 26.70 ms. Fight (4 runs each) 27.07 ms to 27.14 ms against 27.15 ms to 27.20 ms. Emulation thread in the fight 26.96 ms to 27.00 ms against 27.06 ms to 27.11 ms.
  - Checks: 6 of 6 video pictures equal to `gow2-us/vref`, 8 of 8 fight pictures equal to `sbp/f_us44a`. EE cycles 16714792837 (video, 4 runs) and 55545314400 (fight, 9 runs).
  - Result: only the video gain (0.32 ms) is clear. The fight gain (0.08 ms) is in the range of two builds of the same units with another profile (K295: 27.19 ms to 27.25 ms). The fight is not faster than `p61t` (27.02 ms to 27.04 ms, K293).
  - The gain is less than the 5.7 % of the budget lines. Rule: a sample on a line is not the cost of that line. The A53 gives the wait of a load to the instruction after it.

- **K309 Longer groups of VU0 macro operations with one FPCR switch (`eerecomp --long-groups`): the samples at the FPCR writes go from 2.1 % to 1.2 %. Adopted, no regression. The frame gain is in the build spread** (2026-12-06, board VU44, `m15/pfm8.sh`, `m15/pgof.sh`, `m15/uf.sh`, fork `5efa4ea`).
  - Gate 1, cycles against L2 refills (`m15/pfm8.sh`, `vu/ps2run-uel`, the line build of `ueb` with the same `.text`, fight). The refills (event 0x17, one sample for each 500) have about the same distribution as the cycles:

    | Class (emulation thread) | Cycles | L2 refills |
    |---|---:|---:|
    | Units: VU0 macro operations | 18.0 % | 13.3 % |
    | IOP | 13.1 % | 14.1 % |
    | Units: guest loads | 11.7 % | 16.3 % |
    | VIF1 | 9.8 % | 7.6 % |
    | Units: FPU operations | 9.0 % | 8.9 % |
    | Units: integer operations | 6.0 % | 7.9 % |
    | Units: budget | 4.8 % | 6.5 % |

    Thus the misses (also the code misses, K274) are in all parts of the units. The guest loads have the largest excess of refills against cycles, but the IOP, the integer lines, the budget, the stores, the branches and the C library also have more refills than cycles. Rule: this run does not separate the work of the processor from the wait for the memory. Do not base more decisions on it.
  - Gate 2, cost of a mode switch (`vb/msrbench`, core 3): a vector add 3.34 ns, the same add with MRS, MSR and MSR 13.36 ns. One MSR pair costs about 10 ns. In the fight profile of `usdl`, 2.0 % of the samples are on an MSR or MRS of the FPCR or on the instruction after it.
  - Cause: `group_macro_ops` ends a group at each line that is not a macro operation, a 128-bit access or a simple GPR line. In the hot functions of `gen4`, 1757 of 4475 mode scopes have another scope before them in the same straight part. The lines between them: FPU moves and constants, EE FPU operations, MMI operations, 32-bit and 64-bit accesses. `vu::rsqrt` uses the float unit of the host and must stay out.
  - Change (fork, option `--long-groups`, needs `--hot-split`): a new kind of line (Mid) stays in the group. Mid lines: copies and constants of the FPU registers, `fp::ee` add, sub, mul, div, madd and msub (integer arithmetic only), `fp::max`, `fp::min`, `fp::cvt_w_s`, MMI operations with only GPR operands, guest accesses of 8 to 64 bits. An access changes to `PS2_HOT_RZ` or `PS2_HOT_ST_RZ` (old FPCR before the exit). A Mid line ends a deferred segment, thus a redo does not run it again.
  - Units `gow2-us/gen5`: the options of `gen4` and `--long-groups`. Mode scopes in the hot functions 4475 to 3323. The accesses without an own guard go from 65362 to 64264, because an `_RZ` access ends a guard group.
  - Test `tests/codegen_long_groups.py` (new, PASS): two macro operations with an FPU move and a load between them give one group with the `_rz` forms and `PS2_HOT_RZ`. The slow function does not change.
  - Board, `vu/ps2run-ufb` (profile `ufv`, build dir `gow2-us/b-uf`) against `ueb` (in turn): video 26.22 ms and 26.19 ms against 26.39 ms and 26.38 ms. Fight (4 runs each) 27.00 ms to 27.02 ms against 27.07 ms to 27.10 ms, emulation thread 26.89 ms to 26.90 ms against 26.97 ms to 26.99 ms. `ufb` is faster in each pair.
  - Checks: 6 of 6 video pictures equal to `gow2-us/vref`, 8 of 8 fight pictures equal to `sbp/f_us44a`. EE cycles 16714792837 (video, 5 runs) and 55545314400 (fight, 9 runs).
  - Spread: the fight gain (0.07 ms) has the size of the spread of two profiles (K295). In the series of K310, `ufb` gave 26.19 ms and 26.37 ms in the video, thus also the video gain is not certain.
  - Mechanism (`m15/pfm9.sh`, `firmware/recomp/tools/pcsamp/perfsamp-fpcr.py`): samples on an MSR or MRS of the FPCR and on the two instructions after an MSR, fight, emulation thread: `uel` (units `gen4`) 2.07 %, `ufb` (units `gen5`) 1.21 %. This is about 0.23 ms. The 1098 accesses that lost their guard group can take a part of it.
  - Checks without a run of the game: the Mid lines use no float operation of the host (`mmi.hpp` has no float type, `fp::max` and `fp::min` compare integers). `PS2_HOT_RZ` and `PS2_HOT_ST_RZ` have the tests of `PS2_HOT_MISS` and `PS2_HOT_MISS_ST` for each access size. The exit of a Mid access (a guard that fails in a group) did not run in a test: NOT RUN.
  - Tests of the fork `5efa4ea` (2026-12-06): `PLATFORM=zcu106 FLOW=recomp make check` 23 PASS, 0 FAIL. ps2autotests on aarch64 (`make autotests`) with `PS2_EERECOMP_FLAGS` of `gen5` (`--hot-split --guard-groups --group-base --local-budget --defer-high --hot-inline all --preempt-exit --long-groups`): 54 PASS, 1 DIFF (`vu/lower/efu`, the known DIFF). The units of the autotests have the local budget and the preemption exits, but no group of macro operations (0 times `fpcr_on`): their EE code has no VU0 float macro operation (0 calls of `vu::add`, `vu::sub`, `vu::mul` and `vu::madd`). Thus the autotests do not test `--long-groups`. The board runs of GoW2 are its only test with a game.

- **K310 IOP dispatch with the last next block in the slot of the hash table: the fight is 0.12 ms slower. Stopped** (2026-12-06, board VU44, `m15/pgog.sh`, `m15/ug.sh`, not committed).
  - Cause of the test: in the fight profile of `usdl` (K308) the IOP dispatch has about 5.4 % of the emulation thread: `find_block` 1.7 % (most of it on the compare of `pc` in the slot), the loop of `run` 1.6 %, the code compare `code64` 1.5 %, the map lookups 0.5 %.
  - Change: a slot of 32 bytes (`pc`, `len`, `fn`, `next_pc`, `next`) in place of the `aot::Block` of 16 bytes. `run` reads the next block from the slot of the block before, and does the hash lookup only if `next_pc` is not the new pc. The table does not change after `register_blocks`, thus each pair is correct.
  - Test `scripts/test_iop_aot.py` (x86-64, `build/ci`): 6 programs, 3000 trials each, 0 failed.
  - Board, `ugb` (units `gen5`, new profile `ugv`) against `ufb` (in turn): fight 27.11 ms to 27.12 ms against 26.99 ms (4 runs each), video 26.29 ms and 26.46 ms against 26.19 ms and 26.37 ms. Pictures and EE cycles equal.
  - Possible causes: the table has 256 KiB in place of 128 KiB, and each new pair writes a line of the table. Not examined further.

- **K311 Cost of a guest call in the hot unit functions: about 5 % of the emulation thread in the fight** (2026-12-06, `m15/pfm8c.samp` of `vu/ps2run-uel`, `firmware/recomp/tools/pcsamp/perfsamp-calls.py`, no new run).
  - A hot unit function saves 10 register pairs (x19 to x30, d8 to d12), loads some guest registers for all entries, and goes to the entry through a jump table and BR. The epilogue loads the pairs again.
  - Samples of the emulation thread (58803): the unit functions 63.0 %, the part from the start of a unit function to its first BR 3.9 %, the epilogues (loads from sp to RET) 1.1 %. Together about 1.35 ms of each frame. This is a lower limit: a wrong prediction of the BR shows at the target.
  - The line profile gave 6.4 % for the lines without a number, `switch (entry)` and `}`. That value is an attribution of the lines, not a measurement of the code.
- **K312 Exits from the hot functions to the slow functions: many in the video, few in the fight. RAM mirror guards in the hot functions gave no gain, also in only two units** (2026-12-06, board VU44, fork `5efa4ea`, units `gen5`).
  - Counter copy of `gen5` (`firmware/recomp/tools/pcsamp/unit-counters.py`, build with the profile `ufv`, `m15/cnt12.sh` and `m15/cnt13.sh`). The copy is slower and gives no time values. Rates in the stable part of the runs:

    | Count each second | Fight | Video |
    |---|---:|---:|
    | Entries of the hot functions | 0.92 M | 2.75 M |
    | Exits to the slow functions | 3.5 k | 1.28 M |
    | Guest calls in the hot functions | 0.62 M | 1.11 M |
    | Guest calls in the slow functions | 0.3 k | 0.25 M |
    | Preemption exits (`_pre`) | 8.8 k | 7.5 k |

  - Exit histograms of the video. The tool writes them each 30 s, thus the files show the first 60 s of the run (boot and the start of the video), not the window of the frames 1500 to 3300.
    - Run 1: 44.9 M exits in 60 s. 36.5 % come from one store in the byte loop of a `memcpy` (`unit_0071`, key 431), the rest mostly from `unit_006C` (MPEG library).
    - Run 2: 41.0 M exits in 60 s, 36.2 M from single guards (the counter line at 85 s shows 69.2 M exits). Addresses of the single guards that leave: stores to 0x211xxxxx 41.7 %, loads from 0x100xxxxx 38.3 %, stores to 0x100xxxxx 16.7 %, loads from 0x203xxxxx 3.3 %.
    - Thus about 45 % of these exits are the uncached RAM mirror. About 55 % are hardware registers at 0x100xxxxx (IPU, timers, DMAC and INTC are in this range, not split).
  - Test (fork, not committed): `ps2::hot_far` in the second test of `PS2_HOT_MISS`, `PS2_HOT_MISS_ST`, `PS2_HOT_RZ` and `PS2_HOT_ST_RZ`. An address at 0x20000000 to 0x3FFFFFFF changes to the address in the first 32 MiB, and `hw::g_slow_seq` moves as in `store_fast`. New test `tests/hot_mirror.py` (64376 runs, 0 FAIL), `tests/hot_group_base.py` PASS.
  - The first build was a variant for all mirrors (0x20000000 to 0x3FFFFFFF and 0x80000000 to 0xBFFFFFFF) with the profile `ufv` of the old code. `ninja.log` had 120 hash mismatches: the IR profile sees the new branches of the inline function. 120 functions lost their counts, and the video took 29.96 ms and the fight 29.71 ms. Thus a change of an inline runtime function in the units needs a new IR profile (K300 rule: count the hash mismatches).
  - Board with the new profile `umv` (0 hash mismatches, `m15/pgom.sh`, `m15/um.sh`): video 26.56 ms and 26.63 ms against 26.21 ms and 26.25 ms (`ufb`). Fight 27.33 ms and 27.31 ms against 27.08 ms and 27.01 ms. EE cycles of the video equal (16714792837). `.text` 39.83 MB to 44.05 MB: each guard has more code. The A/B stopped after 2 fight runs each, no pictures.
  - Result: the variant for all units is slower in the video and in the fight. The fewer exits in the video gave less than the cost of the larger code. The two effects are not separated.
  - Share of the slow functions in the video (`m15/pfm7v.samp` of `vu/ps2run-usdl`, 45 s to 75 s of the run, emulation thread): 10.91 % (outermost function). `unit_006C_slow` 5.90 % and `unit_0071_slow` 1.33 % in their own lines, the inline memory functions (`fast_ok`, `ld32`, `st32` and others) the rest. This is the work in the slow functions, not the cost of the exits. The line attribution gives 3.4 % to the lines before the first label and after the last label (prologue, `switch (entry)`, epilogue). As in K311, that is an attribution, not a measurement.
  - Second test: the mirror test only in the units `006C` and `0071` (a unit file defines `PS2_HOT_MIRROR`, units `gen5m`, new profile, 0 hash mismatches, `.text` +53 KB). Board (`m15/um.sh`, 2 runs each): video 26.21 ms and 26.19 ms against 26.25 ms and 26.20 ms (`ufb`), fight 26.99 ms and 26.99 ms against 27.06 ms and 27.02 ms. EE cycles of the video equal. The A/B stopped after 2 fight runs each, no pictures.
  - Check of the change (`m15/pfm12.sh`, video samples, emulation thread, outermost function):

    | Function | `ufb` | `umb` (mirror test in two units) |
    |---|---:|---:|
    | `unit_0071_slow` | 1.42 % | 0 % |
    | `unit_0071` | 0.01 % | 1.00 % |
    | `unit_006C_slow` | 7.66 % | 7.61 % |
    | `unit_006C` | 19.58 % | 20.66 % |

  - Thus the `memcpy` of `unit_0071` now stays in the hot function and needs about 0.4 % less. The exits of `unit_006C` are mostly the hardware registers, and its slow share does not change. Its hot share went up by 1.1 % (cause not known). The frame time does not change.
  - Result: stopped. The diff is not published.
- **K313 Leaf functions: a small leaf function gets its own host function for the direct calls (`eerecomp --leaf-functions 40`). Video 26.21 ms to 26.01 ms, fight 27.01 ms to 26.90 ms** (2026-12-06, board VU44, fork `0c19511`, units `gen6`).
  - Entry counts of the fight (counter copy of `gen5`, `firmware/recomp/tools/pcsamp/unit-counters.py`, `m15/cnt14.sh` and `m15/cnt15.sh`, all frames of the run): 56.9 M entries of the hot functions in 4567 places. The 30 most frequent places have 41.9 %, the 300 most frequent 89.4 %. Direct calls 38.4 M, indirect calls (`call()`) 12.2 M.
  - 38.2 % of the entries go to a small leaf: a region from the label of the entry to the first return through r31 with no call, no tail call, no back edge and no goto out of the region. 23.3 % of the entries reach such a leaf through a direct call. The two most frequent leaves (`unit_0062`, entries 115 and 116, 9.6 % of the entries) are reached only through indirect calls.
  - Cost of an entry (K311): about 1.35 ms for about 25 k entries in each frame, thus about 54 ns for each entry. A small leaf has about 2 to 30 EE instructions.
  - Change (fork `0c19511`): after all units are written, `leaf_functions` in `recomp/codegen.cpp` finds the targets of the direct calls. A region with at most N lines, balanced braces, the guard of each group base in the region and a return through r31 becomes a copy in `unit_X_lN`. The function has the prototype of the unit function, and a guard that fails goes to `unit_X_slow` with its key. The direct calls in the hot and slow functions go to it. The unit function keeps the region for its switch, the hand-backs and the indirect calls. Needs `--hot-split` and `--local-budget`.
  - Prototype first (text transform of `gen5`, 123 leaves with at least 1000 direct calls in the fight, units `gen6l`, profile `ulv`, `m15/pgol.sh`, `m15/ul.sh`): video 26.27 ms to 25.94 ms, fight 27.01 ms to 26.89 ms (2 and 4 runs each).
  - Generator (`gen6`: the options of `gen5` and `--leaf-functions 40`, 578 leaves, 6610 direct calls, `gen6.log`). Profile `u6v`, 0 hash mismatches, `.text` 39.83 MB to 39.97 MB. Board (`m15/pgo6.sh`, `m15/u6.sh`, `vu/ps2run-u6b` against `vu/ps2run-ufb`, in turn):

    | Run | `ufb` | `u6b` |
    |---|---|---|
    | Video (2 runs) | 26.21 ms, 26.21 ms | 26.00 ms, 26.02 ms |
    | Fight (4 runs) | 26.99 ms, 27.02 ms, 27.02 ms, 26.99 ms | 26.88 ms, 26.89 ms, 26.89 ms, 26.95 ms |

  - Mechanism (`m15/pfm13*` and `m15/pfm14*`, fight samples, emulation thread, `perfsamp-calls.py`): the entry part of the unit functions 4.10 % to 3.49 %, the epilogues 1.06 % to 0.96 %. The prototype gave 4.08 % to 3.62 % and 1.04 % to 0.84 %.
  - Checks: 6 of 6 video pictures equal to `gow2-us/vref`, 8 of 8 fight pictures equal to `sbp/f_us44a`. EE cycles 16714792837 (video) and 55545314400 (fight) in all runs. `tests/codegen_leaf_functions.py` (new) PASS. `PLATFORM=zcu106 FLOW=recomp make check` 24 PASS, 0 FAIL. ps2autotests with the options of `gen6`: 54 PASS, 1 DIFF (`vu/lower/efu`, the known DIFF). The units of the autotests have 1169 leaf functions. A first autotest run had 1 FAIL: the build of `vu/lower/efu` did not find `libps2runtime.a`. The second run had no FAIL.
  - Open: the indirect calls to a leaf (9.6 % of the entries in the fight) still go through the unit function. The table of the dispatcher (`entries_X`) has no leaf functions.
- **K314 Leaf functions for the dispatcher (option C-C): the leaves are used, but the frame time does not change. Stopped** (2026-12-06, board VU44, `-`, units `gen7`).
  - Change: `UnitInfo` gets a table `leaves` (the leaf function of each entry id or nullptr). `dispatch` calls the leaf function when there is one. The function starts of the analysis and the entries from data words (`Program::weak`) also get leaf functions: 1273 leaves (578 in `gen6`). The two most frequent leaves of the fight (`unit_0062`, entries 115 and 116) are now in the set. The leaves have 31.5 % of the entries of the fight (17.4 % in `gen6`).
  - Board (`m15/pgo7.sh`, `m15/u7.sh`, `vu/ps2run-u7b` against `vu/ps2run-u6b`, in turn): video 26.03 ms and 26.10 ms against 26.01 ms and 26.01 ms, fight 26.91 ms, 26.88 ms, 26.89 ms, 26.92 ms against 26.89 ms, 26.89 ms, 26.90 ms, 26.89 ms. Pictures 6 of 6 and 8 of 8 equal, EE cycles equal. `.text` +80 KB.
  - Samples of the fight (`m15/pfm15u7b.samp` against `m15/pfm14u6b.samp`, emulation thread, outermost function): `unit_0062` 0.71 % to 0.39 % (0.08 % in the unit function, 0.31 % in the two leaves). `ps2::call` 1.45 % to 1.79 %. The second table lookup in the dispatcher costs as much as the leaves save.
  - Tests: `tests/codegen_leaf_functions.py` with the table PASS, `make check` 24 PASS, ps2autotests 54 PASS and 1 known DIFF. Two autotest runs (K313 and K314) had 1 FAIL each in different tests: the build did not find `libps2runtime.a` of the test (a race in the parallel builds of `scripts/autotests.py`). The next run had no FAIL.
  - Samples of the PC writes (event 0x0C, `m15/pfm11.sh`): 1.4 % of them are at a guest call site in the units. Event 0x0E (returns) gave no samples on this kernel (`m15/pfm10.sh`).
- **K315 Calling convention `preserve_none` for the unit functions (option C-A, `eerecomp --unit-cc`, clang 20). Video 26.03 ms to 25.34 ms, fight 26.90 ms to 26.80 ms** (2026-12-06, board VU44, fork `939312c`, units `gen8`).
  - Compiler: clang 18 does not know the attribute on AArch64. clang 20.1.2 comes from the Ubuntu packages (`apt-get download` of `clang-20`, `libclang-cpp20`, `libllvm20`, `llvm-20`, `libclang-common-20-dev`, `libclang-rt-20-dev`, `libclang1-20`), unpacked with `dpkg-deb -x` into `firmware/build/zcu106/recomp/clang20/root`. No installation, no sudo. Wrappers in `clang20/bin` (`clang-20`, `clang++-20`, `llvm-profdata-20`, `llvm-size-20`, `llvm-objdump-20`) set `LD_LIBRARY_PATH`.
  - The resource dir with the aarch64 profile runtime of clang 20: `RECOMP_CLANG=.../clang20/bin/clang-20 RECOMP_RT_VERSION=20.1.2-0ubuntu1~24.04.3 firmware/recomp/scripts/pgo-rt.sh firmware/build/zcu106/recomp/clang20/rd`. `gow2-board-build.sh` takes `RECOMP_CC`, `RECOMP_CXX`, `RECOMP_PGO_RD` and more cmake options after the profile. Make the profile with `llvm-profdata-20`.
  - Gate 0: a small file with `[[clang::preserve_none]]` for `aarch64-linux-gnu` saves only x29 and x30 at the entry. The arguments come in x20, x21 and x22.
  - Change (fork `939312c`): the macro `PS2_UNIT_CC` (`ps2/attr.hpp`) is the attribute when the cmake option `PS2_PRESERVE_NONE` is ON. `eerecomp --unit-cc` puts it on the unit functions, `_slow`, `_pre` and the leaf functions. `UnitFn`, `dispatch` and `call` have it in the runtime. The code that is translated while the game runs gets `call` through the host table, and bit 63 of the layout word holds the setting. Thus a library with a different setting is refused (from the code, not tested). Units without the option do not compile with a runtime with the option (`UnitFn`, `musttail`). The default is OFF, thus a build with clang 18 is unchanged.
  - Prototype first: a text transform of `gen6` (`gen8`). The output of `eerecomp --unit-cc` with the options of `gen6` is equal to `gen8` in all files (`diff -r`). `gen8.log` is the log of that `eerecomp` run (output folder `gen9`, then deleted).
  - Prologue of `unit_0062`: clang 18 and clang 20 save x19 to x23, x29 and x30 (4 store instructions). With `preserve_none`: x29 and x30 only (1 store instruction). `.text` 39.97 MB (clang 18), 40.15 MB (clang 20), 42.83 MB (clang 20 with `preserve_none`): the callers now keep their values across the calls.
  - Board (`m15/pgoc0.sh`, `m15/pgoc1.sh`, `m15/c2.sh`, three programs in turn, each with its own IR profile, 0 hash mismatches):

    | Run | `u6b` (clang 18, units `gen6`) | `c0b` (clang 20, units `gen6`) | `c1b` (clang 20, `preserve_none`, units `gen8`) |
    |---|---|---|---|
    | Video (2 runs) | 25.96 ms, 26.01 ms | 26.37 ms, 26.36 ms | 25.24 ms, 25.44 ms |
    | Fight (4 runs) | 26.86 ms, 26.88 ms, 26.96 ms, 26.89 ms | 26.91 ms, 26.90 ms, 26.91 ms, 26.90 ms | 26.80 ms, 26.80 ms, 26.81 ms, 26.79 ms |

  - Video again (`m15/c3.sh`, 4 more runs each, in turn): `u6b` 26.06 ms, 26.06 ms, 26.03 ms, 26.07 ms, `c1b` 25.36 ms, 25.36 ms, 25.32 ms, 25.34 ms. The mean of the 6 runs: `u6b` 26.03 ms, `c1b` 25.34 ms.
  - The compiler change alone makes the video 0.4 ms slower. The calling convention gives about 1.0 ms against `c0b` in the video and 0.1 ms in the fight.
  - Video samples (`m15/pfm17u6b.samp`, `m15/pfm17c1b.samp`, emulation thread, outermost function, share of the samples): `unit_006C` 19.86 % to 18.91 %, `unit_0024` 4.11 % to 3.79 %. The runtime functions get a larger share, more than the 2.7 % shorter frame gives: `ipu::read32` 2.32 % to 2.56 %, `dmac::ipu_pull` 2.35 % to 2.58 %, `dmac::write` 1.04 % to 1.26 %, `slow_ld32` 1.46 % to 1.63 %. Thus a part of the loss of clang 20 is in the runtime (IPU, DMAC, slow memory access). There are no samples of `c0b` in the video.
  - Mechanism (`m15/pfm16*.samp`, fight, emulation thread, `perfsamp-calls.py`): entry part 3.67 % (`u6b`), 3.62 % (`c0b`), 3.17 % (`c1b`). Epilogues 0.95 %, 0.94 %, 0.35 %. The load after the epilogue 0.08 %, 0.10 %, 0.20 %. `ps2::call` 1.38 %, 1.38 %, 1.37 %: the indirect path did not become slower. The entry part ends at the first BR of the jump table, the same shape in the three programs. Only `m15/pfm16c1b.samp` is kept.
  - Checks: 8 of 8 fight pictures equal to `sbp/f_us44a` and 6 of 6 video pictures equal to `gow2-us/vref` for `c0b` and `c1b`. EE cycles 55545314400 (fight) and 16714792837 (video) in all runs.
  - Tests: `tests/codegen_unit_cc.py` (new) PASS: the macro on each function head, no other change of the text, a compile with clang 18 and a compile with clang 20 and `PS2_PRESERVE_NONE` (for the x86-64 target of the PC, because the test has no aarch64 sysroot). Units without the option and a runtime with it must not compile. Without a clang 19 or later the second part is NOT RUN. `make check` 25 PASS, 0 FAIL. ps2autotests with the options of `gen6` and `--unit-cc` (clang 18, thus the macro is empty): 54 PASS, 1 known DIFF. The first autotest run after `make build` again had 1 FAIL with a missing `libps2runtime.a` (third time, K313, K314), the second run had no FAIL.
  - ps2autotests with the convention (aarch64, qemu): `RECOMP_CLANG` = a wrapper of `clang++-20 -DPS2_PRESERVE_NONE`, the options of `gen6` and `--unit-cc`, `CXXFLAGS=-DPS2_KEY_PN`: 54 PASS, 1 known DIFF. The units have the prologue of `preserve_none` (only x29 and x30), `.comment` clang 20.1.2.
  - Rule: the key of the shared runtime of the autotests (`build/runtime-native-<key>`, fork `scripts/runtime.sh`) has the file stamp of `cxx-aarch64.sh`, not `RECOMP_CLANG`. A first run with `RECOMP_CLANG` of clang 20 used the folder of clang 18 again: ninja compiled only the changed files, and all 55 runners stopped with a segmentation fault. Give a different `CXXFLAGS` (a marker define) for another compiler, and delete the folder after the run. With an own folder the same test passed.
  - Open: the program needs clang 20. The make flow of fpga-ps2, the autotests and the code that is translated while the game runs use clang 18. The fight and the video runs translate no code while the game runs.
- **K316 Fight profile of `vu/ps2run-c1b` (clang 20, `preserve_none`) and four candidates that the counts stop** (2026-12-06, board VU44, analysis, no change of the program).
  - Line profile: `gow2-us/b-c20pl` (deleted, the twin of `c4b` is `b-c4l`) was the build of `c1b` with `-gline-tables-only`. With clang 20 the `.text` is not equal (the layout moves), but each function has the same size. `firmware/recomp/tools/pcsamp/perfsamp-remap.py` maps each sample to the same function and offset in the twin. Fight samples `m15/pfm16c1b.samp`, emulation thread: EE units 63.4 %, IOP 13.0 %, VIF 10.0 %, GS queue 3.7 %, SPU2 3.4 %.
  - Innermost functions (share of the emulation thread): `vif::run_dry` 6.8 % (3.3 % on the load of the command word, `vif.cpp:597`), `set32` 4.4 %, `cut` 4.0 % and `cut2` 1.9 %, guest loads 3.1 %, `iop::code64` 1.9 %, `iop::find_block` 1.8 %, SPU2 `join` and `spin` 1.9 %.
  - VU0 add without `cut` for operands with the same sign: with the same sign the bits that `cut` clears do not change the sum after the rounding toward zero. A counter copy (`m15/cut.sh`, temporary counter in `vu.hpp`, not committed) counted 121.8 M calls of `cut` in 65 s of the fight. In 15 % of them all 4 lanes have the same sign. `cut2` had 76.9 M calls and 47 % with the same sign. The check of the sign costs about as much as the skipped `cut`. Not done.
  - Branch mispredictions (`m15/pfm18.sh`, event 0x10, one sample for each 200, fight): about 96000 for each frame in the emulation thread, thus about 0.6 ms. Only 2.45 % of them are in the entry part of the unit functions (`perfsamp-calls.py`), and `run_dry` has 11.7 %. Thus the entry through the jump table costs instructions and loads, not mispredictions. Option C-B gets less than K311 expected.
  - SPU2 worker (`PS2_SPU2_THREAD=1`): 8897 samples against 58136 of the emulation thread, thus busy about 15 % of the time. The emulation thread waits for it in `join` (1.9 %). The interpolation with a pitch that is not 0x1000 (`spu2.cpp:361`) has 14 % of the worker. A vector form makes the wait shorter by about 0.05 ms only. Not done.
  - IOP: each compiled block first compares its code with the words of the profile (`code64`, 1.9 %). A write epoch (a check only after a write into a code page) can save most of this, about 0.3 ms to 0.5 ms. But 113 places in the runtime write the IOP memory (IOP stores, SIF, CDVD, SPU2, the EE side). A missed place runs old code without an error. Not done (PLAN_PERFORMANCE section 21.4, candidate I-E).
- **K317 IOP code check only after a write into the page of the block (`PS2_IOP_PROTECT=1`, candidate I-E): fight 26.81 ms to 26.59 ms, video 25.38 ms to 25.27 ms** (2026-12-06, board VU44, fork `6e6c4d1`, units `gen10`).
  - Change: the MMU finds the writes, not an audit of the 113 places of K316. At each vblank start the runtime makes the 4 KiB pages with compiled blocks read-only (`aot::protect_code`, `runtime/src/iop/cpu.cpp`). A write from any place stops at the fault. The handler sets the epoch of the page odd and makes the page writable. A block in one page (1790 of 1802 blocks) checks its code only when the epoch of its page is not the one of its last good check. A fault outside these pages goes to the handler from before (`host/main.cpp`). `scripts/iop_aot.py` writes the new check. Units `gen10`: `gen8` with `iop_blocks.cpp` in the new form (a scratch transform, the same text as the new `iop_aot.py`).
  - First form (protection at each vblank): 13250 faults in 3600 vblanks of the video. Video 25.50 ms against 25.30 ms of `c1b`, fight 26.77 ms against 26.81 ms. Each fault costs a signal and two `mprotect` calls with a TLB flush on all cores.
  - Back-off: after the n-th write after a protection the page stays writable for 2^n - 1 vblanks (n at most 10), and its blocks check their code at each run. Then 89 faults in 2400 vblanks (video) and 54 faults in 2400 vblanks (fight).
  - Board (`m15/pgoc3.sh`, `m15/c6.sh`, profile `c3v` with `PS2_IOP_PROTECT=1`, in turn):

    | Run | `c1b` | `c3b` with `PS2_IOP_PROTECT=0` | `c3b` with `PS2_IOP_PROTECT=1` |
    |---|---|---|---|
    | Video (2 runs) | 25.42 ms, 25.34 ms | 25.34 ms, 25.42 ms | 25.28 ms, 25.26 ms |
    | Fight (4 runs) | 26.80 ms, 26.81 ms, 26.81 ms, 26.81 ms | 27.21 ms, 27.20 ms, 27.20 ms, 27.19 ms | 26.59 ms, 26.58 ms, 26.58 ms, 26.60 ms |

  - Without the protection the same program is 0.4 ms slower in the fight: the profile has the check as rare code. Thus use the program only with `PS2_IOP_PROTECT=1`, or make the protection the default.
  - Checks: 8 of 8 fight pictures and 6 of 6 video pictures equal, EE cycles equal in all runs. `tests/iop_protect.cpp` (new, 12 checks: epochs, fault, kStale after a write, back-off, the handler from before) PASS on x86-64 and in `make check` (qemu-aarch64). `scripts/test_iop_aot.py`: 6 x 3000 trials, 0 failed. `make check` 27 PASS, 0 FAIL. ps2autotests 54 PASS, 1 known DIFF.
- **K318 Defaults of the board program: clang 20 with `preserve_none`, the IOP code protection on. Program `c4b`: fight 26.58 ms, video 25.26 ms** (2026-12-06, board VU44, fork `4328792`, the pin on the GitHub branch `fpga-ps2`).
  - The fork turns the code protection of K317 on by default. `PS2_IOP_PROTECT=0` disables it. The fork document `docs/iop-aot.md` tells how it works. `tests/iop_protect.cpp` examines the default.
  - `gow2-board-build.sh` uses `recomp/clang20` and `-DPS2_PRESERVE_NONE=ON` by default. `RECOMP_CC`, `RECOMP_CXX`, `RECOMP_PGO_RD` and `RECOMP_PRESERVE_NONE` change this. The new script `firmware/recomp/scripts/clang20.sh` makes `recomp/clang20` again (download, unpack, wrappers, profile runtime). A test in a scratch folder gave the same `clang-20` binary.
  - `make check` and the ps2autotests still use clang 18 (`PS2_PRESERVE_NONE` is OFF there). The translation while the game runs (`ee_live`) also uses the compiler of the host: units of a `--unit-cc` build need clang 19 or later there.
  - Board (`m15/pgoc4.sh`, `m15/c7.sh`, `c4b` with its own profile `c4v`, `c3b` with `PS2_IOP_PROTECT=1` in turn): video 25.27 ms, 25.25 ms (`c3b`: 25.29 ms, 25.23 ms). Fight 26.58 ms in all 4 runs (`c3b`: 26.57 ms to 26.59 ms). Thus `c4b` and `c3b` are equal. 8 of 8 fight pictures and 6 of 6 video pictures equal, EE cycles equal.
- **K319 Vector forms of the MMI operations and of `hld128`/`hst128` (candidate V-A): video 25.32 ms to 24.94 ms, fight 26.59 ms to 26.50 ms** (2026-12-06, board VU44, fork `ca83020`, units `gen10`).
  - Find: video samples of `c4b` (`m15/pfmv5.sh`, `m15/pfmv5.samp`, emulation thread): EE units 52.7 %, IPU 27.5 %, DMAC 7.9 %. The hottest game code is a loop of motion compensation in `unit_006C` (`L_002B2EB8`: `LQ`, `PADDH`, `PMINH`, `PMAXH`, `PPACB`, `SQ`). Its machine code writes each register to the `Cpu` struct and loads it again at once (`str q14, [x4, #0x190]`, then `ldr q23, [x4, #0x190]` for `c.r[25]`). `set32` with 5.4 % is the same effect.
  - Cause: a 16-byte `memcpy` (`hld128`, `PS2_SHUF`) stays `llvm.memcpy` until the back end. Thus the optimizer does not forward the stored value to the next load. The lane loops of `PS2_LANES` read the register field by field. A vector load alone made the code worse (the lane loops split the vector into halves).
  - Change (fork `ca83020`, only for AArch64 with clang): `hld128` and `hst128` use an unaligned vector type with `may_alias`. Add, subtract, compare, minimum, maximum, logic, `PCPYLD`, `PCPYUD` and the shifts by an immediate are operations of vector types. `PS2_SHUF` reads and writes the vector field of the union, not a `memcpy`. A typical block: 31 instructions, before 52. `QFSRV` still goes through the stack.
  - Test: `tests/mmi_neon.cpp` checks the 22 new forms (also with the destination equal to a source, with equal lanes for the compares) and `hld128`/`hst128` at each byte offset. PASS with clang 18 and clang 20, `-O0` and `-O2`, aarch64 (qemu) and x86-64. A wrong compare (`!=` for `PCEQH`) gives FAIL. `make check` runs it now (29 PASS, 0 FAIL). ps2autotests 54 PASS, 1 known DIFF (one more run after the known missing `libps2runtime.a` in the first run).
  - Board (`m15/pgoc5.sh`, `m15/c8.sh`, `c5b` with its own profile `c5v`, `c4b` in turn, 0 hash mismatches):

    | Run | `c4b` | `c5b` |
    |---|---|---|
    | Video (4 runs) | 25.33 ms, 25.26 ms, 25.28 ms, 25.39 ms | 24.94 ms, 24.96 ms, 24.91 ms, 24.93 ms |
    | Fight (4 runs) | 26.58 ms, 26.62 ms, 26.58 ms, 26.57 ms | 26.50 ms, 26.50 ms, 26.49 ms, 26.50 ms |

  - Checks: 8 of 8 fight pictures and 6 of 6 video pictures equal, EE cycles equal in all runs.
  - The video reaches the target of 25 ms. The fight needs 1.5 ms more.
  - Writes into the IOP memory with the code protection of K317 (examined for K318 and K319): all places write with `memcpy`, `memset` or stores in the process (disc, `io`, SIF, SPU2 DMA, kernel, `libs.cpp`, `thread.cpp`). No `read`, `fread` or `recv` writes into it, thus no write gets EFAULT without a signal. `protect_code` runs after `iop::async::join()`, thus no IOP job writes at that time.
  - The board has no clang (only `g++`). Thus the translation while the game runs cannot work there now, also not for `--unit-cc` units.
- **K320 Copies of whole registers and VU0 register access through the vector field (`eerecomp --vec-copies`): fight 26.45 ms to 26.40 ms, video 24.94 ms to 24.80 ms. A queue of SPU2 ticks gives nothing** (2026-12-06, board VU44, fork `-`, units `gen11`).
  - Fight samples of `c5b` (`m15/pfm21.sh`, `m15/pfm21c5b.samp`, line twin `gow2-us/b-c5l`, emulation thread): EE units 65.8 %, IOP 11.3 %, VIF 10.4 %, GS queue 4.3 %, SPU2 4.0 %. By kind of line: VU0 16.3 %, loads 14.4 %, FPU 8.3 %, ALU 6.6 %. The entry `switch (entry)` 1.6 %. No single large item.
  - Find: the VU0 code has the effect of K319 too. A copy of a whole register (`c.vu0.vf[6] = c.r[5]`, QMTC2 and QMFC2, 11089 copies in the units, and the 8071 copies and restores of the deferred segments) is a copy of the union, thus a 16-byte `memcpy`. The next operation loads the register again (`str q1, [x0, #800]`, then `ldr q2, [x0, #800]`). `simd::load` and `simd::to_reg` of `vu.hpp` also used a 16-byte `memcpy`, and the two-lane forms wrote 8 bytes of a 16-byte register.
  - A helper that returns a `Reg128` was worse: clang splits the union into two 64-bit integers. The copy of the field (`c.vu0.vf[6].ub16 = c.r[5].ub16`) gives a clean result. `Reg128` must stay trivially copyable (the state streams of `state.hpp` require it), thus the change is in the generated text.
  - Change: fork `-` (`simd::load`, `simd::to_reg` and the halves through the field `uw4`), fork `-` (`eerecomp --vec-copies`: a last pass over the units writes the copies, saves and restores through `.ub16`). The output of `eerecomp` with the options of `gen8` and `--vec-copies` is equal to the prototype `gen11` (a text transform of `gen10`) in all files that `eerecomp` writes. `gen11.log` is the log of that run. Store-to-load round trips of 128-bit registers in `unit_0011`: 187 before, 32 after (static count).
  - Tests: `tests/codegen_vec_copies.py` (new, QMTC2, QMFC2 and a deferred segment: each copy gets `.ub16`, no other change, the two outputs compile) PASS. `tests/vu_macro_simd.cpp` 9 of 9 PASS with clang 18 and clang 20 (aarch64, qemu). `make check` runs both now: 32 PASS, 0 FAIL. ps2autotests with `--vec-copies` 54 PASS, 1 known DIFF (one more run after the known link error in the first run).
  - Board (`m15/pgoc6.sh`, `m15/c9.sh`, `c6b` with its own profile `c6v`, `c5b` in turn, 0 hash mismatches):

    | Run | `c5b` | `c6b` |
    |---|---|---|
    | Video (4 runs) | 24.93 ms, 24.95 ms, 24.85 ms, 25.01 ms | 24.79 ms, 24.76 ms, 24.80 ms, 24.86 ms |
    | Fight (4 runs) | 26.45 ms, 26.45 ms, 26.45 ms, 26.44 ms | 26.40 ms, 26.40 ms, 26.40 ms, 26.40 ms |

  - Checks: 8 of 8 fight pictures and 6 of 6 video pictures equal, EE cycles equal in all runs.
  - The emulation thread of the fight waits for other threads: the SPU2 worker 3.7 % (`join` at the tick 2.3 %, at the SPU2 writes 1.0 %, at the reads 0.4 %), the VIF1 copier of the GS queue 2.0 % (`wait_copies`). The IOP runs in slices, thus several ticks come in a short host time, and each tick waited for the render of the tick before.
  - Stopped: a queue of 4 ticks for the SPU2 worker (fork `-`, program `c7b`, profile `c7v`). A tick waits only when the queue is full, the accesses from outside wait for all ticks. Fight 26.40 ms, 26.40 ms, 26.41 ms, 26.42 ms against 26.40 ms, 26.41 ms, 26.40 ms, 26.40 ms of `c6b`. Video 24.95 ms against 24.84 ms. The wait goes to the SPU2 writes. The sound of the fight (`PS2_DUMP_AUDIO`) and the pictures were equal.

## 19. Real time, picture rate and sound (M11, M12)

- **K218 M11a: the fight runs at 60 Hz, and the game gives a new picture at each vsync. The real time target is 16.67 ms for each frame** (2026-11-18, x86 host with a temporary counter, not committed).
  - Run: `build/native-gow2/ps2run` of the fork (`9261945`), `PS2_THREADS=0`, the state `sbp/s8900.state`, the pad script `sbp/presses.txt`, 11300 frames. EE cycles 55545375724, equal to the board.
  - `g_options.pal` is 0 in the fight (from the saved state). The EE cycles from frame 9500 to 11200 are 8355846768, thus 4915204 for each frame (`frame_cycles()` = 294912000 / 60).
  - SMODE2 has INT = 1 and FFMD = 0 (interlace, field mode). DISPFB1 and DISPFB2 change only 4 times in the run. Thus the game does not flip with DISPFB, and the count of DISPFB changes does not show the picture rate.
  - The wait function 0x00186D38 (K198) runs one time in each frame (1700 calls in 1700 frames). Each call waits for the next vsync (target 1, counter 0). The GS gets about 72000 primitives in each vsync. Thus the game draws a new picture at each vsync: 60 pictures each second.
  - The delay loop of the wait has 402392 passes of 7 EE cycles in each frame. That is 2.82 M of the 4.92 M EE cycles (57.3 %). Thus the game code has about 2.10 M EE instructions of work in each frame (the budget counts one cycle for each instruction).
  - The board program (`generated/gow2-v6`) runs these passes at once (K198). The x86 program (`generated/gow2`) runs them one by one.
  - The HDMI output of the board runs at 720x576 and 50 Hz (`PS2_GS_FPGA_MODE` of `sbp/gamen.sh`). It is not the rate of the game.
  - Rule: real time for this game is 16.67 ms for each frame (not 20.00 ms). Measure the picture rate with the calls of the wait function, not with DISPFB.
- **K219 M11: the state of VU24 without a new bitstream** (2026-11-18, board VU24, `vu/ps2run-vc`, run variables of K217). The emulation thread, VU1 and the GS all need about 38 ms of each frame. The EE code needs about 15 A53 clocks for each EE instruction.
  - M11h, board: A53 1199.99 MHz (governor `userspace`, maximum OPP), APLL 2400 MHz, DPLL 1066.7 MHz, 3.9 GB RAM, no swap. The IRQs of eth0, UART, HDMI and the frame buffer go to CPU 0. Bitstream md5 `2f4c6a86b5efe9cebc5cc1783efc5cf2` (VU24).
  - M11c, 4 runs of `sbp/gamen.sh` (`m11/runc.sh`), all with EE cycles 55545375724 (`gamen.sh` takes no pictures, thus no picture compare):

    | Run | Frame | Emulation | Vector units | Render |
    |---|---:|---:|---:|---:|
    | m11c1 | 39.41 ms | 38.55 ms | 22.68 ms | 22.80 ms |
    | m11c2 | 39.31 ms | 38.25 ms | 22.41 ms | 23.01 ms |
    | m11c3 | 39.66 ms | 38.59 ms | 22.80 ms | 22.90 ms |
    | m11c4 (`PS2_QUEUE_STATS=1`) | 39.30 ms | 38.04 ms | 23.51 ms | 23.04 ms |

    Median: frame 39.36 ms, emulation 38.40 ms. The PMU runs m11p and m11s gave 39.41 ms and 39.49 ms.
  - M11d, counters (`sbp/cnt.py`, GS clocks at 200 MHz). The samples are from 30 s after the start to 10 s before the end, and 3 runs are equal within 1 %:

    | Counter | All | Early half | Late half |
    |---|---:|---:|---:|
    | GS busy | 96.7 % (7.62 M clocks, 38.1 ms) | 99.8 % | 92 % to 94 % |
    | GS lane wait (counter 13) | 17.9 % | 18.5 % | 17 % |
    | VU1_RUN (program in work) | 96 % (37.8 ms) | 96.3 % | 94 % to 96 % |
    | VU1_ACT | 99.2 % to 99.7 % | 100 % | 97 % to 99 % |
    | VU1_XSTALL (PATH1 FIFO full) | 4.3 % | 8.3 % | 0.3 % |
    | VU1_STARVE (waits for the ring) | 4.5 % | 4.5 % | 4.6 % |
    | VU1 pairs | 4.0 M for each frame | 3.9 M | 4.2 M |

  - M11e, render path: the render thread has 66.6 % of its samples in `gsfpga_gif_write`, 9.1 % in `Fpga::gif`, 7.8 % in `Ring::pop`. In the early half the GS stops the ring (GS busy 99.8 %, VU1 waits for the PATH1 FIFO 8.3 %). In the late half VU1 stops it (VU1_RUN 94 % to 96 %, XSTALL 0.3 %). The render queue had 53 consumer sleeps (44 ms) in one second of the fight. The VU queue consumer sleeps about 40 % of the time.
  - M11f, PMU samples (`vb/perfsamp`, 30 s, 2000 Hz, `m11/m11s.samp`), emulation thread by area. EE code `gen::` 67.4 % (25.9 ms), VIF1 and DMAC 11.3 % (4.3 ms), IOP 8.1 % (3.1 ms). Ring copy 4.2 % (1.6 ms), SPU2 3.6 % (1.4 ms), other 2.5 %, VU0 macro functions outside `gen::` 1.1 %. The VU0 macros are inline in `gen::` (`PS2_VU_MACRO_INLINE=1`). The vector-unit thread: `queue::post` and its `memcpy` 28 %, `vu1fpga::data` 17.3 %, VIF `execute` and UNPACK 39 %. The copy thread: 15 % of one CPU.
  - M11b, PMU counters (`vb/perfcnt`, new tool `firmware/recomp/tools/pcsamp/perfcnt.c`, 30 s, `m11/m11p.cnt`):

    | Thread | Clocks each second | IPC | L1D refills / 1000 instr. | L2 refills / 1000 instr. | Branch misses / 1000 instr. |
    |---|---:|---:|---:|---:|---:|
    | Emulation | 1199.8 M | 0.59 | 4.0 | 5.0 | 5.3 |
    | Vector units | 678.1 M | 0.84 | 4.8 | 4.8 | 3.3 |
    | Render | 661.1 M | 0.35 | 7.5 | 12.7 | 8.7 |
    | Copy | 167.4 M | 0.53 | 3.9 | 12.0 | 10.1 |

    The events 0x23 and 0x24 (stall front end and back end) read 0 on this kernel. L2 refills above the L1D refills show many instruction fetch misses.
  - M11b, A53 work for each EE instruction (Estimate from Board and Host). `gen::` needs 25.9 ms = 31.1 M A53 clocks for 2.10 M EE instructions (K218). That is about 15 A53 clocks for each EE instruction. With the IPC of the thread (0.59): about 9 A53 instructions for each EE instruction. The VU0 macro instructions are in this count, and each of them needs many A53 instructions (K141).
  - M11g: the fork has no switch that removes one unit and keeps the other units. `PS2_GS_FPGA_MODEL` replaces the GS by a model, but VU1 in the FPGA needs the real GS block. Thus the bounds come from M11c and M11d: emulation 38.4 ms, VU1 37.8 ms, GS 38.1 ms (early 39.3 ms). NOT RUN: a run with one unit removed.
  - M11i (Mali-400 benchmark): NOT RUN, low priority.
  - Rule: the three units are within 3 % of each other. A gain on one unit gives less than about 1 ms on the frame. 60 pictures each second need a factor of about 2.3 on each of the three units.
- **K220 HDMI at 640x480 and 60 Hz for GoW2: the live fight gives a picture. The board scripts set this mode** (2026-11-18, board VU24, `vu/ps2run-vc`).
  - Decision of the user: real time (16.67 ms) and 60 Hz on HDMI (PLAN D7, O28).
  - The runtime selects the DRM mode from the PAL bit of the program (`open_display` in `runtime/src/gs/fpga.cpp`). The board scripts in `/var/tmp/hb/gow2` set `PS2_GS_FPGA_MODE=720x576@50` before. Now all of them set `640x480@60`.
  - Run `sbp/live.sh n60` (fight to frame 10500, run variables of K217): log "DRM live output ... mode 640x480@60". 1586 frames shown, 0 dropped, 13 display frames skipped. The HDMI capture reports the input 640x480 at 59.99 Hz and shows the fight (visual check of one snapshot).
  - The log line "DRM wait for the flip: no event" (2 times) is also in older runs at 720x576.
  - Entry 8 on the card still gives 720x576 at 50 Hz to the Linux console. The runtime changes the mode when the program starts. Thus the card does not change.
- **K221 A slower EE makes GoW2 skip frames, and the game time stays correct. At 25 pictures each second the game keeps the speed of the original** (2026-11-18, x86 host, temporary patch, not committed).
  - Patch (temporary, `runtime/src/system.cpp` of the fork): `PS2_EE_SCALE=S` makes each budget unit S EE cycles. `now()` multiplies the used budget with S, `set_budget()` divides the cycles by S. Thus the game code needs S times more EE time, as the EE cycle rate of other emulators. A counter in the wait function 0x00186D38 (K218) logs each game frame.
  - Runs: state `sbp/s8900.state`, pad script, `PS2_THREADS=0`, `PS2_NO_SPIN_SKIP=1`, pictures each 10 vsyncs up to vsync 9500.

    | S | Game frames in the vsyncs 8900 to 9499 | Pictures each second | Lag against S = 1 (vsyncs 8960 to 9500) |
    |---:|---:|---:|---|
    | 1 | 595 | about 60 | 0 |
    | 2 | 60 of 60 in the vsyncs 9500 to 9559 | about 60 | — |
    | 3 | 552 | about 55 | +10, the same from 8960 to 9500 |
    | 7 | 250 | about 25 | +40 to +60, the same from 8960 to 9500 |

  - Lag method: for each picture of S = 3 and S = 7, the picture of S = 1 with the smallest mean square difference. Size 160 x 120, grey. The grid is 10 vsyncs.
  - With S = 3 the wait function sees the vsync counter at 1 or 2 when it starts. The game reads this counter and moves its time by the number of vsyncs. Thus the cutscene and the tutorial text keep their speed in vsyncs. Without this, S = 7 (42 % of the game frames) would be at vsync 9130 of S = 1 at vsync 9450.
  - The lag comes in the first 60 vsyncs after the state load and does not grow later. In the fight (from vsync 9500) the pictures differ because the enemies react to other times. Thus the fight is not compared.
  - The IOP and the SPU2 run on the EE time. If the emulated time is real time, the sound is correct (Estimate, not measured).
  - Rule: GoW2 can run in real time with fewer pictures. The host work for each emulated second goes down with the number of game frames. On the board one game frame needs about 39 ms (K219). 25 game frames need about 0.98 s each second, 20 game frames about 0.8 s (Estimate). The work for each vsync of IOP and SPU2 stays.
- **K222 M12: with `PS2_EE_SCALE=7` and a timer pace with catch-up, GoW2 runs on the ZCU106 in real time** (2026-11-18, board VU24, fork `a29dfc2`, `vu/ps2run-sc`). The rate is about 20 pictures each second.
  - Fork `46a12cd`: option `PS2_EE_SCALE` (K221). With S = 1 the fight gives the same EE cycles (55545375724, x86). The ps2autotests with S = 3: 54 PASS, 1 DIFF (`vu/lower/efu`, the known DIFF).
  - Fork `a29dfc2`: `PS2_GS_FPGA_PACE` now also works with the live display. The timer pace catches up a lag of up to 6 vsyncs.
  - Fight without display (`sbp/gamen.sh`, run variables of K217, vsyncs 9500 to 11200). The pictures each second are an estimate from the starts of DMA channel 1 (S = 1: 4790 starts at 60 pictures each second):

    | S | Wall time for each vsync | Emulation thread | DMA channel 1 starts | Pictures each second (Estimate) |
    |---:|---:|---:|---:|---:|
    | 1 | 39.32 ms | 38.26 ms | 4790 | 60 |
    | 5 | 18.09 ms | 18.08 ms | 2284 | 29 |
    | 6 | 15.02 ms | 14.99 ms | 1764 | 22 |
    | 7 | 13.67 ms | 13.59 ms | 1580 | 20 |
    | 8 | 12.80 ms | 12.09 ms | 1359 | 17 |
    | 9 | 11.16 ms | 10.50 ms | 1218 | 15 |

  - Live HDMI 640x480 at 60 Hz with HDMI sound (`m12/runs*.sh`):

    | S | Pace | Wall time for each vsync | Sound |
    |---:|---|---:|---|
    | 7 | none (flip wait) | 13.51 ms | the game runs faster than real time |
    | 6 | `vsync` | 18.66 ms | 22.05 s of 44.70 s stretched |
    | 7 | `vsync` | 19.48 ms | 28.46 s of 45.48 s stretched |
    | 5 | `timer` | 19.06 ms | 41.92 s of 46.08 s stretched |
    | 6 | `timer` | 16.69 ms | 2.56 s of 40.32 s stretched |
    | 7 | `timer` | 16.69 ms | 0.14 s of 40.05 s stretched |

  - All live runs had 0 ALSA underruns. The sound became empty 1 or 2 times for about 1 s. The cause is not known. Possibly it is the start after the state load.
  - Without a pace the game sends few flips. Thus the flip wait does not hold the emulation, and the game runs too fast. The `vsync` pace loses a full period for each late vsync, because it does not catch up. The work of a vsync changes, thus only the mean value must be below 16.68 ms.
  - HDMI clip of 10 s at S = 6 (capture 30 pictures each second): 145 picture changes, the fight shows correctly. Sound mean level −11.6 dB.
  - Rule: S = 7 is the default for the user (`m12/play.sh`). S = 6 gives more pictures but has less margin (15.09 ms of 16.68 ms).
- **K223 A fixed EE scale is not sufficient: in the intro the GS and VU1 are the limit. `PS2_EE_SCALE=auto` adjusts the scale to the pace** (2026-11-18, board VU24, fork `3a8df8b`, `vu/ps2run-sc`).
  - Test of the user with S = 7 (`m12/play.sh`): the intro was slow, the sound had gaps, and the start key did not skip the intro.
  - Intro from the boot without display (vsyncs 1500 to 5500, `m12/intro.sh`). Correction (K264): at these vsyncs the game shows the title menu, not the intro:

    | S | Wall time for each vsync | Emulation thread | DMA channel 1 starts | Fence wait |
    |---:|---:|---:|---:|---:|
    | 1 | 31.56 ms | 15.19 ms | 10982 | 169.5 s |
    | 7 | 24.93 ms | 12.53 ms | 8477 | 129.0 s |

  - Cause: the intro has little EE work for each picture. With S = 7 the game still draws 77 % of the pictures. The emulation thread waits for the GS (fence wait). Thus the scale for real time changes with the scene.
  - Fix 1 (fork `3a8df8b`): `PS2_EE_SCALE=auto[:MAX]` (default MAX 16). The timer pace of the FPGA GS gives the slack of each vsync to `ee_scale_feedback()`. Each 30 vsyncs: mean below −10 ms gives ×1.4, below 1.5 ms gives ×1.15, above 5 ms gives ÷1.03. A new scale applies at the next `set_budget()`, thus `now()` does not jump. With S = 1 the fight on x86 gives the same EE cycles (55545375724).
  - Fix 2: `evdev_pad.cpp` lost a press when the press and the release came in the same read (keys of the remote keyboard). A new press now stays on for at least 150 ms.
  - Live runs with `auto`, timer pace and HDMI sound (`m12/auto.sh`). Each run starts with S = 1:

    | Run | Wall time for each vsync | Range of S | Sound |
    |---|---:|---|---|
    | Intro, first controller (×1.15 and ÷1.08 at 1 ms and 4 ms) | 17.76 ms | 8.7 to 14.2, oscillates | 62.55 s dropped, 6.21 s empty |
    | Intro, ÷1.03 above 5 ms | 16.68 ms | 2.1 to 14.4 | 17.89 s of 100.17 s stretched |
    | Intro, final controller | 16.69 ms | 2.4 to 16.0 | 6.82 s of 96.03 s stretched, 0.63 s empty |
    | Fight from the state, final controller | 16.68 ms | 2.7 to 7.5 | 5.89 s of 42.84 s stretched, 0.92 s empty |

  - The fight with a fixed S = 7 had 0.14 s stretched (K222). With `auto` the start from S = 1 after the state load gives most of the stretch. One fight run had no sound: `snd_pcm_set_params` gave `Input/output error` directly after the end of the run before. The next run had sound.
- **K224 The sound gaps that the user hears come from the path after the runtime** (2026-11-18, board VU24, fork `3684db1`, HDMI capture device). The capture device receives only 94 % of the HDMI samples.
  - Fork `3684db1`: the auto scale uses windows of 10 vsyncs. Factors: ×1.5 below −5 ms, ×1.15 below 1.5 ms, ÷1.02 above 6 ms. `PS2_AUDIO_BUFFER_MS` sets the waiting sound of the pipe.
  - Stretch with the faster controller (each run starts with S = 1): intro 2.63 s of 94.41 s. Fight 2.15 s of 40.92 s. Before: 6.82 s and 5.89 s (K223). The buffer size (60, 150, 250 ms) changed the stretch only a little (5.6 s to 6.3 s).
  - Gaps in the HDMI capture (`/clip?format=wav`, 50 ms windows with RMS below 30, gaps of 0.1 s or more):

    | Source | Mode | Gaps in 60 s | Clip length |
    |---|---|---:|---:|
    | Game, `auto` (main menu) | 640x480@60 | 21 to 24 | 55.9 s to 56.0 s |
    | Game, fixed S = 16 (main menu) | 640x480@60 | 21 to 24 | 55.9 s to 56.1 s |
    | Sine 440 Hz of `m12/sine.py` (libasound, 0 xruns), game without sound | 640x480@60 | 22 | 53.9 s |
    | The same sine | 720x576@50 | 17 | 55.8 s |

  - The chip output has no gap. Test: x86 with S = 1, 4 and 16 (last 60 s up to vsync 7200, `PS2_DUMP_AUDIO`), and the board with S = 16. ALSA of the same board run: 0 s dropped, 0.10 s stretched, 0 underruns.
  - HDMI capture: `audio.bytes` grows by 45108 frames each second (93.97 % of 48000). The ALSA device of the board takes 48000 frames each second, otherwise the pipe of the runtime drops sound (0 s dropped). Thus about 6 % of the samples are lost between the HDMI output and `arecord` on the capture computer.
  - Without an HDMI picture, `arecord` of the capture computer stops with "Input/output error" and restarts each 10 s.
  - Not known: the HDMI TX of the bitstream (audio clock regeneration) or the USB capture device loses the samples. A second sink (TV or monitor with speakers) can tell. K91 also found gaps in the capture.
- **K225 The intro cutscene of GoW2 does not compensate `PS2_EE_SCALE`: the pictures come late against the sound. The menu and the fight compensate** (2026-11-18, x86 and board VU24, fork `f8c7a10`).
  - Test of the user on a monitor (without the capture device): the start of the game is good. The video of the intro is too slow.
  - NFS of the board (`game/disc.iso`, cache empty): 75.2 MB/s and 70.0 MB/s sequential. A random read of 32 KiB needs 0.73 ms (cache empty). A DVD of the PS2 gives about 4 MB/s with seeks of 100 ms and more. Thus NFS is not the limit.
  - x86, new game (cross at vsync 1300 and 1400), pictures each 60 vsyncs. The scene of the woman (S = 1 at vsync 3900) comes later with a higher S:

    | S | Vsync of the scene | Lag |
    |---:|---:|---:|
    | 1 | 3900 | 0 |
    | 4 | about 4500 | about 10 s |
    | 6 | about 5700 | about 30 s |
    | 8 | about 6300 | about 40 s |
    | 16 | after 6900 | more than 50 s |

  - The sound of the chip is the same at each S (x86, S = 1, 8 and 16, correlation 1.000). Only the offset of the boot differs: 2.72 s at S = 8 and 6.54 s at S = 16. Thus in the cutscene the pictures come late against the sound.
  - Test of a rule (not kept): the scale goes down when the emulation thread computes less than 80 % of the wall time. In the menu the emulation thread also computes only about 50 % (it waits for the GS), but the menu compensates the scale. With the rule the menu took 31.54 ms for each vsync (before: 16.70 ms). Thus this value does not tell the cutscene from the menu.
  - The HDMI sound of the board gives `Input/output error` at `snd_pcm_set_params` after a change of the sink (capture device or monitor). 5 s of retries did not help. A boot repaired it.
  - The runs `ngold` and `ngnew` (`m12/ng.sh` with `--frames-dir`) are not valid. The read-back of the pictures from the FPGA each 60 vsyncs gave about 50 vsyncs each second.
  - Rule: `PS2_EE_SCALE` works only in scenes that compute their time from the vsyncs (menu, fight). In the cutscene each S > 1 delays the pictures. On the board the cutscene with S = 1 needs about 31.6 ms for each vsync (K223, GS and VU1).
  - The intro cutscene after "new game" cannot be skipped. Test on x86 with S = 1: start (vsync 2200 to 2440), cross (2500 to 2620) and triangle (2680, 2740). These keys give the same pictures up to vsync 3360 as a run without keys. `m12/play.sh` with `STATE=sbp/s8900.state` starts after the intro, before the first fight.
  - Options (2026-11-21):

    | Option | Change | Result in the cutscene | Risk |
    |---|---|---|---|
    | A | The auto scale finds the cutscene (a game address) and uses S = 1 | pictures and sound stay together, both at about 53 % of the speed (31.6 ms for each vsync) | an address of one game, the sound is stretched |
    | B | Skip the VU1 and GS work of each second frame | real time possible with S = 1 | the VIF1 data also loads programs and constants into the VU memory, a skip can corrupt the state |
    | C | No change | the pictures come late against the sound | none |

  - Decision 2026-11-21: option C. A and B do not give real time with sound and pictures together. The cutscene needs GS and VU1 about 1.9 times faster (M10). To play without the intro, start `m12/play.sh` with `STATE=sbp/s8900.state`.
