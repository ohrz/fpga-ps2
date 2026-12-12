# fpga-ps2: build and use

This document gives the procedures of fpga-ps2: build of the base system, network boot, the PS2 runtime,
the GS dump, the GS HDL and the board runs. The overview is in the [README](../README.md).
Run all commands from the root of the repository.

## Preparation

1. Clone the fork of ps2-native-recomp and the other sources of `firmware/recomp/checkouts.txt` at the pinned commits:

       make checkouts

2. Do a check of the repository without hardware:

       make test

   Step 11 of the check examines the Markdown files with the ASD-STE100 rules (needs `node`).
   To examine one file, run `node firmware/recomp/scripts/ste-check.mjs FILE.md`. Add `--all` to see the notes.
   Step 12 checks the fight report with synthetic data. See [M14-R1a](../PLAN_PERFORMANCE.md#r1a) for the local archive test.

3. Load the Xilinx environment before each build:

       source /opt/Xilinx/2025.2/Vivado/settings64.sh
       source /opt/Xilinx/2025.2/Vitis/settings64.sh

## Base system: Ubuntu 24.04 over TFTP and NFS

The base system has no PL design. The board gets the kernel and the device tree over TFTP.
The root file system is on this computer and the board mounts it over NFS.

1. Build the kernel and the kernel packages:

       PLATFORM=zcu106 FLOW=kernel make build

2. Build the root file system (sudo). The password of `root` and `fpga` is `fpga`:

       PLATFORM=zcu106 FLOW=rootfs make build

3. Put the kernel modules and the host name `recomp-zcu106` into the root file system (sudo).
   Do this step again after each kernel build:

       PLATFORM=zcu106 FLOW=netboot make install

4. Export the root file system over NFS and copy the boot files to `/srv/tftp/recomp-zcu106` (sudo):

       PLATFORM=zcu106 FLOW=netboot make tftpboot

5. Boot the board with boot menu entry 3 (see "Boot menu entry").
   If the card does not have entry 3, type the U-Boot commands that step 4 shows.

## HDMI output (optional)

The HDMI design of the base system (`zcu106_hdmi`) gives a display output.
For the details, refer to `firmware/targets/zcu106/sw/hdmi/README.md`.

1. Build the bitstream and the XSA (Vivado):

       PLATFORM=zcu106 TOPLEVEL=zcu106_hdmi FLOW=vivado make create
       PLATFORM=zcu106 TOPLEVEL=zcu106_hdmi FLOW=vivado make build
       PLATFORM=zcu106 TOPLEVEL=zcu106_hdmi FLOW=vivado make xsa-export

2. Build the HDMI kernel modules and the HDMI device tree. The device tree needs the clone of device-tree-xlnx:

       firmware/targets/zcu106/sw/hdmi/build-hdmi-modules.sh
       VIVADO_VER=2025.2 firmware/common/scripts/checkout.sh device-tree-xlnx
       firmware/targets/zcu106/sw/hdmi/build-hdmi-dtb.sh

3. Make the boot directory. The HDMI installer of the base system needs it:

       PLATFORM=zcu106 FLOW=boot make copy

4. Install the HDMI bundle into the root file system, then copy the files to the TFTP server (sudo):

       PLATFORM=zcu106 FLOW=netboot make install
       PLATFORM=zcu106 FLOW=netboot make tftpboot

If the TFTP server has the bitstream of the design, boot menu entry 3 loads it.
If the TFTP server does not have it, entry 3 boots the base system.
`RECOMP_DESIGN` selects the design: `zcu106_hdmi` (default) or `zcu106_hdmi_gs` (with the FPGA GS).

To copy only a new bitstream or DTB, use `tftp-copy`. It needs no sudo if you own the TFTP directory (KNOWLEDGE K74):

    PLATFORM=zcu106 FLOW=netboot RECOMP_DESIGN=zcu106_hdmi_gs make tftp-copy

## Boot menu entry

The boot menu is in the `uEnv.txt` on the SD card of the ZCU106. `FLOW=boot make copy` makes a `uEnv.txt` with the
entries 0 to 2 (SD, TFTP/NFS, SD with HDMI). The entry of fpga-ps2 is entry 3 (`RECOMP_BOOTMENU`).
It gets all files from the TFTP server and the NFS server.

CAUTION: Make a backup copy of the `uEnv.txt` on the card before a change. A wrong `uEnv.txt` stops the boot.

1. Make the block:

       PLATFORM=zcu106 FLOW=netboot make uenv

2. Make a backup copy of the `uEnv.txt` on the card.
3. Append `firmware/build/zcu106/2025.2/netboot/uEnv-recomp.txt` to the `uEnv.txt` on the card one time.

To remove the entry, remove the lines from `>>> fpga-ps2` to `<<< fpga-ps2`.

## PS2 runtime for aarch64

The runtime of ps2-native-recomp is cross-built on the PC. qemu-aarch64 runs the tests.
The PC needs clang 18, cmake, ninja, `qemu-user-static`, Python 3 and Node.js.
The root file system (`FLOW=rootfs make build`) is the sysroot.

1. Source the Vivado settings. The flow uses the aarch64 linker of the Vitis toolchain:

       source /opt/Xilinx/2025.2/Vivado/settings64.sh

2. Build the tools for the PC:

       PLATFORM=zcu106 FLOW=recomp make tools

3. Build the runtime and the test programs for aarch64:

       PLATFORM=zcu106 FLOW=recomp make build

4. Run the tests without a disc:

       PLATFORM=zcu106 FLOW=recomp make check

5. Optional: run the ps2autotests. The script downloads them from GitHub:

       PLATFORM=zcu106 FLOW=recomp make autotests

6. Build the homebrew programs (ps2sdk samples and gsKit examples) in Docker. Recompile them for x86-64 and aarch64,
   and compare the pictures. The aarch64 part takes about 5 minutes for each program:

       PLATFORM=zcu106 FLOW=recomp make homebrew

   The x86-64 run also writes a GS dump of each program (`homebrew/x86/<program>/gs.dump`).
   At the end, `make homebrew` runs step 7.

7. Replay the GS dumps with `ps2gsreplay` on x86-64 and on aarch64 (qemu). Compare the pictures with the x86-64 run:

       PLATFORM=zcu106 FLOW=recomp make gsreplay

### Game program with PGO (K186)

Profile-guided optimization uses a run of the fight as the profile. Do the steps in the fork `_Checkouts/ps2-native-recomp`.
Use the CMake values of a usual game build (`PS2_GENERATED`, `RECOMP_SYSROOT`, `RECOMP_LD`, compiler `clang-18`).

1. Make the clang resource directory with the aarch64 profile runtime:

       firmware/recomp/scripts/pgo-rt.sh firmware/build/zcu106/recomp/pgo/rd

2. Configure a build tree with `-DRECOMP_PGO_GEN=<repository>/firmware/build/zcu106/recomp/pgo/rd -DRECOMP_PGO_IR=1`. Build `ps2run`.
   `RECOMP_PGO_IR=1` gives an IR level profile. Its block counts are correct in the unit functions, and the fight is 0.8 ms faster than with a front end profile (K273).
3. Run the fight on the board with `LLVM_PROFILE_FILE=/var/tmp/hb/gow2/sbp/pg.profraw`. The run is slower (49 ms for each frame with `RECOMP_PGO_IR=1`).
4. Merge the profile on the PC:

       llvm-profdata-18 merge -o firmware/build/zcu106/recomp/pgo/gow2-fight-ir1.profdata <NFS root>/var/tmp/hb/gow2/sbp/pg.profraw

5. Configure a second build tree with `-DRECOMP_PGO_USE=<repository>/firmware/build/zcu106/recomp/pgo/gow2-fight-ir1.profdata`. Build `ps2run`.
   The toolchain file then also sets `PS2_VU_MACRO_INLINE=1`: the VU0 macro instructions can be inlined at the hot calls (K195).

The profile contains names of the game functions. Keep it in `firmware/build`. Do not put it in a repository.
Make a new profile after a large change of the runtime or of the generated code.

### Hot and slow functions of the units (K237)

The option `--hot-split` of `eerecomp` writes a hot function and a slow function for each unit.
The hot function has a guard at each memory access and no call of a slow path.
The option `--guard-groups` (with `--hot-split`) gives one range guard to a group of accesses with the same base register (K250).

1. Make the units with the option:

       build/tools/eerecomp <ELF> --entries <entries file> --hot-split --guard-groups --out generated/<name>

   For `scripts/port.sh` and the ps2autotests, set `PS2_EERECOMP_FLAGS="--hot-split --guard-groups"`.
2. Make a new PGO profile for these units (procedure above). The profile of units without `--hot-split` does not apply. The option `--guard-groups` does not change the function hash, thus it keeps the profile.
3. Disassemble the program. Make sure that the hot functions have no call of a slow path (`ps2::ld*_slow`, `ps2::st*_slow`).

The option `--preempt-exit` (with `--hot-split`) moves the preemption check of a back edge out of the loop of a hot function (K307).
It changes the function hash. Make a new PGO profile for these units.

The option `--long-groups` (with `--hot-split`) keeps more integer lines in a group of VU0 macro operations, thus the group sets the FPCR mode fewer times (K309).
It changes the function hash. Make a new PGO profile for these units.

The option `--leaf-functions N` (with `--hot-split` and `--local-budget`) gives each small leaf function with a direct call its own host function (K313).
N is the maximum number of lines of the leaf. The direct calls go to the new function. It changes the function hash. Make a new PGO profile for these units.

The option `--unit-cc` puts the macro `PS2_UNIT_CC` on the unit functions (K315).
With the cmake option `-DPS2_PRESERVE_NONE=ON` the macro is the calling convention `preserve_none`. This needs clang 19 or later.
`gow2-board-build.sh` uses clang 20 with `-DPS2_PRESERVE_NONE=ON` by default (K318). Thus the units need `--unit-cc`.
To make the clang 20 in `firmware/build/zcu106/recomp/clang20`, run `firmware/recomp/scripts/clang20.sh`. It needs no sudo.
Make the profile with `clang20/bin/llvm-profdata-20`. For clang 18 and units without `--unit-cc`, read the head of `gow2-board-build.sh`.

The option `--vec-copies` writes each copy of a whole register (QMTC2, QMFC2, the copies of a deferred segment) through the vector field `.ub16` (K320).
A copy of the union is a 16-byte `memcpy`, and the next operation then loads the register from memory again. It changes the function hash. Make a new PGO profile for these units.

The option `--defer-high` (with `--hot-split`) checks the high results of the VU0 macro operations one time for each segment (K275).
It changes the function hash. Make a new PGO profile for these units.
With `PS2_VU0_MACRO_FLAGS=1` each deferred segment runs two times. The result is correct, but slower.

The toolchain file sets `PS2_NO_WATCH=1` and the clang option `-mllvm -cgp-max-address-users-to-scan=1000000` for all builds.
It also sets `-mllvm -capture-tracking-max-uses-to-explore=1000000`: the attribute `PS2_NE` of the fork needs it (K247).
Thus the option `PS2_WATCH` of the runtime has no function in the board program.

### Guest RAM at a fixed host address (K238)

`-DRECOMP_RAM_HOST=0` puts the guest RAM at the host address 0 and the scratchpad at the host address 0x70000000.
Then a guest address is a host address, and a memory access needs no address of an array.

| Variable (CMake or environment) | Default | Function |
|---|---|---|
| `RECOMP_RAM_HOST` | not set | Host address of the guest RAM. Not set: the RAM is an array of the program |
| `RECOMP_IMAGE_BASE` | 0x80000000 | Link address of the program if `RECOMP_RAM_HOST` is set. It must be above the scratchpad map |
| `PS2_RAM_HUGE` (run time) | 1 | 0: no request for huge pages for the RAM map |

- The program must run as root: a map below `vm.mmap_min_addr` needs this.
- The program stops with a message if a map fails.
- Use the same value of `RECOMP_RAM_HOST` for the instrumented build and for the optimized build.
- The option is for the board program. The tests (`make check`, `make autotests`) run without it.

## GS dump and GS HDL (PLAN M5)

The fork has a GS input stream (`runtime/src/gs/tap.hpp`). A GS backend gets all GIF data, reads,
resets and vertical blanks in the order of the GS. The dump writer is the first backend.
The format is in `_Checkouts/ps2-native-recomp/docs/gs-dump.md`.

New HDL for the GS is in `firmware/recomp/hdl/gs` (VHDL-2008). The test vectors come from the CPU GS of the fork.
The simulator is nvc 1.23.1 (LLVM 18) in `/usr/local` if it is installed, else GHDL (KNOWLEDGE K64).

1. Write a dump of a recompiled program. Use the environment value `PS2_GS_DUMP`:

       PS2_GS=cpu PS2_GS_DUMP=game.gsd ps2run --disc <disc> --game-dir <dir> --frames 600 --frames-dir shots

2. Replay the dump. The pictures must be the same as the pictures in `shots`:

       firmware/build/zcu106/recomp/x86/ps2gsreplay game.gsd --frames-dir replay

3. Simulate the GS HDL. The step makes the vectors, then runs the testbench:

       PLATFORM=zcu106 FLOW=recomp make sim

   For M14, use nvc (D9). Add `GHDL="$PWD/firmware/recomp/scripts/nvc-ghdl.sh"` to require nvc.

   The default level is `SIM_LEVEL=quick`: 10 percent of the random vectors and short lists of dumps (KNOWLEDGE K98).
   Before a bitstream, run the full level:

       PLATFORM=zcu106 FLOW=recomp SIM_LEVEL=full make sim

4. Run the mutation tests. A mutation that survives the quick level runs again with the vectors of the full level:

       PLATFORM=zcu106 FLOW=recomp make mutate

### Run a homebrew program with the FPGA GS backend

1. Run `PLATFORM=zcu106 FLOW=recomp make homebrew` one time (the game builds and the reference dumps).
2. Run `PLATFORM=zcu106 FLOW=recomp make relink`.
3. Optional: add `RELINK_CASES="x86/gskit-basic aarch64/draw-vu1"` for the offline tests.
4. Find the programs in `firmware/build/zcu106/recomp/relink/<arch>/ps2run-<sample>`.
5. On the board, set `PS2_GS=fpga` (or `PS2_GS=fpga-mirror`) for the program.

### Game sound over HDMI (PLAN M7)

The design `zcu106_hdmi_gs` has the HDMI audio path of AMD (`AUDIO_EN=1`, default). The runtime plays the sound of
the game on the HDMI card of the board. The HDMI sink must accept sound (an EDID with audio).

1. Build the bitstream and the DTB with the same `AUDIO_EN` value. For a design without audio, set `AUDIO_EN=0`
   for both commands:

       PLATFORM=zcu106 TOPLEVEL=zcu106_hdmi_gs FLOW=vivado make create
       PLATFORM=zcu106 TOPLEVEL=zcu106_hdmi_gs FLOW=vivado make build
       firmware/recomp/scripts/build-gs-dtb.sh

2. Link the programs (`make relink`) and put the files on the TFTP server (`tftp-copy`, see above).
3. Boot entry 3. Make sure that `cat /proc/asound/cards` shows the card `xlnxhdmisndcard`.
4. Start the program without `PS2_AUDIO_ALSA`. The runtime uses the HDMI card if it exists.

| Environment value | Effect |
|---|---|
| `PS2_AUDIO_ALSA` not set | the HDMI card if it exists, else no sound |
| `PS2_AUDIO_ALSA=0` | no sound |
| `PS2_AUDIO_ALSA=<device>` | the ALSA device, for example `plughw:CARD=xlnxhdmisndcard,DEV=0` |
| `PS2_AUDIO_STRETCH=0` | no time stretch: silence when the game is slow |
| `PS2_AUDIO_PACE=1` | the sound sets the pace of the emulation (default: the GS sets it) |

To play a test tone of 440 Hz without a game, use `ps2alsatest --tone plughw:CARD=xlnxhdmisndcard,DEV=0 10`.
`make check` builds `ps2alsatest` in `firmware/build/zcu106/recomp/aarch64`.

### GS memory on chip (PLAN M9b)

The environment value `GS_MEM_ONCHIP=1` puts the GS memory of `zcu106_hdmi_gs` into the chip (`gs_pcache`, K90).
The default is 0 (GS memory in DDR with a 64 KiB cache). The backend and the DTB do not change.

1. Set `GS_MEM_ONCHIP=1` for `make create` and `make build`.
2. Do the other steps as for a usual bitstream.

Other environment values of `zcu106_hdmi_gs.tcl`. Set them for `make create` and `make build`:

| Value | Default | Effect | Use |
|---|---|---|---|
| `GS_MHZ` | 200 | GS clock in MHz | 200 |
| `GS_TEX_COMPACT` | 0 | 1 selects the compact bilinear filter (20 clocks instead of 51) | 1 |
| `GS_FAST_FP` | 0 | 1 selects the FAST fp32 units of `gs_tri_stq` and `gs_sprite_uv` | 1 |
| `GS_TEX_HUM` | 0 | 1 selects the texture cache with hit under miss. GoW2 is slower with it (K111) | 0 |
| `GS_MEM_QUAD` | 0 | 1 selects `gs_quad_path` (4 pixel lanes) as the GS memory. GoW2 is slower with it (K108) | 0 |
| `GS_QTEX` | 1 | With `GS_MEM_QUAD=1`: 1 adds `gs_tri_qtex`. It does not fit into the device (K105) | — |
| `GS_TRI_COV` | 0 | 1 selects `gs_tri_cov`: 8 scan positions of a triangle in each clock (K116) | 1 |
| `GS_TEX_LINE` | 0 | 1 fills a line of the texture cache with one read of 16 words on the line lane of `gs_pcache` (K118) | 1 |
| `GS_DUAL_WR` | 0 | 1 selects the second write lane of `gs_pcache`: a frame word and a Z word in one clock (K120). Needs `GS_MEM_ONCHIP=1`, `GS_MEM_QUAD=0`, `GS_TEX_HUM=0` | 1 |
| `GS_LIN_FIXED` | 0 | 1 selects the fixed point bilinear filter (3 clocks, class R of PLAN D17, K121). The pictures are not the pictures of the float filter | 1 |
| `GS_LIN_DIRECT` | 0 | 1 gives the fractions of a bilinear item from the core to the texture unit (16 clocks less, exact, K122) | 1 |
| `GS_LIN_FASTSUB` | 0 | 1 selects the integer path of the bilinear address unit (6 clocks in place of 16, exact). Needs `GS_LIN_DIRECT=1` | 1 |
| `GS_LIN_SHORT` | 0 | 1 selects the short decode and TFX stages of the bilinear path (5 clocks less, exact) | 1 |
| `GS_PIX_SHORT` | 0 | 1 selects `gs_pixel` with 5 clocks (`gs_blend` with 3 clocks, exact) | 1 |
| `GS_SB_FAST` | 0 | 1 selects the short release of the word scoreboard (1 clock less, exact) | 1 |
| `GS_URAM_CAS` | 0 | URAM blocks in one cascade chain of a bank of `gs_pstore`. 0 is one chain for each bank. 4 closes the timing (K123) | 4 |
| `GS_TILE` | 0 | 1 selects `gs_tile`: a SPRITE without texture in tiles of 8 pixels on the tile lane of `gs_pcache` (K124). Needs `GS_MEM_ONCHIP=1`, `GS_MEM_QUAD=0`, `GS_TEX_HUM=0` | 1 |
| `GS_TRI_FIXED` | 0 | 1 selects `gs_tri_dda`: integer planes for the triangle attributes. The pictures follow the CPU GS with `PS2_GS_TRI_FIXED=1` (K125) | 1 |
| `GS_TTILE` | 0 | 1 selects `gs_ttile`: a TRIANGLE with texture and the bilinear filter in tiles with 2 texture lanes (K126). Needs `GS_TILE=1`, `GS_TRI_FIXED=1`, `GS_TEX_LINE=1`, `GS_LIN_FIXED=1`, `GS_LIN_DIRECT=1`, `GS_LIN_SHORT=1`, `GS_LIN_FASTSUB=1` | 1 |
| `GS_SPR_FIXED` | 0 | 1 sends a SPRITE with texture through `gs_tri_dda` and the tile path. The pictures follow the CPU GS with `PS2_GS_SPR_FIXED=1`. Needs `GS_TTILE=1` | 1 |
| `GS_TT_NOTEX` | 0 | 1 draws a TRIANGLE without texture in tiles (`gs_ttile`). Needs `GS_TTILE=1` | 1 |
| `GS_TT_NEAR` | 0 | 1 draws a primitive with texture and the nearest filter in tiles (`gs_ttile`). Needs `GS_TTILE=1` | 1 |
| `GS_TT_LANES` | 2 | Number of texture lanes of `gs_ttile` (2 or 4). Needs `GS_TTILE=1` | 2 |
| `GS_TT_CHAIN` | 0 | 1 starts the next tile triangle with the same context while the triangle before is in `gs_ttile` and `gs_tile` (S9a, K156). Needs `GS_TTILE=1` | 1 |
| `GS_TT_PIPE` | 0 | 1 does the setup of the next tile triangle of a chain while `gs_tri_dda` rasters the triangle before (S9b). Needs `GS_TT_CHAIN=1` | 1 |
| `GS_OVL_RECT` | 0 | 1 gives the overlap rule of a SPRITE the pages of the sprite rectangle and a 2D test of the page rows and columns. It also gives the shifted rectangle rule of a SPRITE (K161) | 1 |
| `GS_TEX_PREF` | 0 | 1 gives the texture cache of the pixel path a prefetch of the next line for nearest quads (K172) | 1 |
| `GS_TEX_LOOK` | 0 | Look ahead of the texture cache of the pixel path in quads, with a write update that can wait (K193) | 16 |
| `GS_TT_SET_BITS` | 5 | 2 ** `GS_TT_SET_BITS` sets of 4 lines in the cache of each texture lane of `gs_ttile` (2 to 7). Each step up doubles the block RAM of the lane caches (K175) | 6 |
| `GS_TT_CT16` | 0 | 1 sends a frame in PSMCT16 or PSMCT16S through the tile path, for example the channel shuffle sprites (K182). Needs `GS_TTILE=1` | 1 |
| `GS_TT_PREF` | 0 | 1 gives the cache of each texture lane a prefetch of the next line for nearest samples (K182). Needs `GS_TTILE=1` | 1 |
| `GS_TT_LOOK` | 0 | Look ahead of each texture lane: the lane finds the lines of the next `GS_TT_LOOK` quads before its cache (K183). 0 is off | 16 |
| `GS_TT_SBUF` | 0 | 1 gives each texture lane a line buffer of 2 lines for the lines of the look ahead (K184). Needs `GS_TT_LOOK` > 0 | 1 |
| `GS_XF_GROUP` | 0 | 1 lets `gs_xfer` write 4 pixels in each clock for PSMT4 IMAGE transfers with DSAX and RRW multiples of 32 (K188) | 1 |
| `GS_TT_SBOX` | 0 | 1 lets `gs_tile` check a textured SPRITE of the tile path with the sprite rectangle, not with the full SCISSOR area (K196). Needs `GS_TTILE=1` | 1 |
| `GS_TT_COV2` | 0 | 1 gives `gs_tri_dda` a second `gs_tri_cov` for the queued triangle (bit-exact, K200) | 1 |
| `GS_TCOPY` | 0 | 1 lets `gs_tile` copy the texels of a SPRITE that has a texture without CLUT and exactly one texel for each pixel (K256). Needs `GS_TILE=1` and `GS_TTILE=1` | 1 (from VU34) |
| `GS_TT_ZPRE` | 0 | 1 gives `gs_ttile` an early Z test of each tile record: a record whose pixels all fail the Z test uses no texture lane (K263). Needs `GS_TT_CHAIN=1` and `GS_TT_PIPE=1` | 1 (from VU35) |
| `GS_TT_SPAN` | 0 | 1 lets `gs_tri_cov` scan in each tile line only the columns of the triangle, not the full box. The records stay the same (K266) | 1 (from VU41: menu 23.76 ms to 20.30 ms, K266) |
| `GS_GIF_FIFO` | 32 | Quadwords in the FIFO of the GIF ring reader `gs_gifdma`. The reader has `GS_GIF_FIFO` / 16 bursts open (K279) | 128 (from VU42: VU1_STARVE 2.4 % to 0.1 %, fight −0.16 ms, K279) |
| `GS_TT_CHPRIM` | 0 | 1: a PRIM write with the value of PRIM does not end a tile chain (G-S1, K232). Needs `GS_TT_CHAIN=1` | 1 (from VU27) |
| `GS_XF_TILE` | 0 | 1 lets `gs_xfer` write 4 pixels in each clock through the tile lane for PSMCT32 IMAGE transfers with DSAX and RRW multiples of 4 (G-S2, K233). Needs `GS_TILE=1` | 1 (from VU38: menu 24.47 ms to 23.76 ms, K265. VU28: fight gain 0.05 to 0.10 ms, K233, K235) |
| `GS_CH_FAST` | 0 | Sum of the fast steps of a tile chain (K239). 1: `gs_ttile` copies the planes of the next triangle when the last group of the triangle before left stage 4. 2: the decision window in a chain has 4 clocks. 4: vertex pops while a triangle waits in the setup pipe. Needs `GS_TT_CHAIN=1` and `GS_TT_PIPE=1` | 7 (from VU29) |
| `GS_VU_FAST` | 0 | Sum of the fast steps of VU1 (needs `GS_VU1=1`). 1: `vu_fmac` has a latency of 4 clocks (`LAT4`, K243). 2: the divide unit makes 6 quotient bits in each clock and DIV writes Q in the last step (`QFAST`, K244). 4: a lower word that reads the flags waits fewer clocks (`FLFAST`, K249). 8: the EFU does 3 digit steps in each clock (`EITER = 3`, K251). 16: after ILW and ILWR only a pair that uses the VI register of the load waits (`LDFAST`, K252). 32: a word waits only for a pending write of a VF lane that it reads (`LHAZ`, K253). 64: an early MAC and a lookup of the flags for the next pair (`FLNEXT`, needs 4, K281) | 3 (VU30 and VU31), 7 (VU32), 63 (VU33 to VU42), 127 (from VU43) |
| `GS_TT_SUFAST` | 0 | 1 gives `gs_tri_dda` the faster setup of about 24 clocks. 9 words of the full fight frame differ, the cause is not known (K200) | 0 |
| `GS_VU1` | 0 | 1 adds VU1 (`vu1_port` with `vu1_core`) in front of `gs_core`. The runtime uses it with `PS2_VU1_FPGA=1` (K133) | 1 |
| `GS_VU_MHZ` | `GS_MHZ` / 2 | Frequency of the VU clock with `GS_VU1=1`. The two clocks can be not related (K153). The VU clock of 150 MHz starts with VU4 (K165) | 150 |
| `GS_VU_PF_LOG2` | 11 | Depth of the PATH1 FIFO of `vu1_port` with `GS_VU1=1`: 2 ** `GS_VU_PF_LOG2` quadwords. VU1 can run ahead of `gs_core` by this number of quadwords (K165) | 14 |
| `GS_VU_P1DDR` | 0 | 1 with `GS_VU1=1`: an overflow ring of 16 MiB in DDR (0x71000000, the free part of the reserved region) behind the PATH1 FIFO. The unit is `vu_p1ddr`, master `m_p1_axi` on the fourth port of `gs_axi`. The ring takes the PATH1 quadwords when the FIFO is half full (K171) | 1 |
| `GS_VU_DOVL` | 0 | 1 with `GS_VU1=1`: a DATA command (VIF1 UNPACK) writes the data memory of VU1 while a program runs. CODE, RUN, PASS and DATA after FLUSH wait for the end of the program. Needs the fork `0e91107` or later (sync bit, K194) | 1 |
| `GS_VU_DUAL` | 0 | 1 with `GS_VU_DOVL=1`: two VU1 cores with speculation (`vu1_dual`, K202). The design does not fit into the device (K202) | 0 |
| `GS_PERF_CLASS` | 0 | 1 changes 8 counters of `gs_core` to exclusive bins (measurement bitstream, `PLAN_PERFORMANCE.md` section 3.3) | 1 |
| `GS_PHYS_OPT` | 1 | 1 runs phys_opt after the placement and after the route (AggressiveExplore) | 1 |
| `GS_NO_RX` | 0 | 1 removes the HDMI input from the design (K152). Build the DTB with the same value: `GS_NO_RX=1 firmware/recomp/scripts/build-gs-dtb.sh` | 1 |
| `GS_AXI_DIRECT` | 0 | 1 removes the SmartConnect `gs_axi`. Each master of the GS gets its own PS port: HP2, HP0, HPC0 and HPC1 (K230). Needs `GS_NO_RX=1` | 1 (from VU25) |

The column "Use" gives the values of the present bitstream VU19 (K200).
`PLAN_PERFORMANCE.md` has the area, the timing and the performance of each unit.

Ports of `gs_pcache` for the core (`NB` banks, default 4). Requests of the same clock must use different banks:

| Port | Use | Priority in a bank |
|---|---|---|
| Client port | All clients of `gs_memarb` | 1 (highest) |
| Write lane (`i_w1_*`, M9h) | Core write if the page is the page of the clock before | 2 |
| Read lane (`i_l1_*`, M9g) | Z word of a pixel if the page is the page of the clock before | 3 |
| Line lane (`i_ln_*`, S2, generic `LINE`) | 16 words of a line for the texture cache. It reads 8 rows, 2 in each bank | 4 (only the free banks) |
| Tile lane (`i_tr_*`, `i_tw_*`, S4 part 2, generic `TILE`) | 8 words of a tile (4 x 2 pixels) for `gs_tile`. It uses one row in each bank | Only in a clock without a request of the other ports |

The current frame times are in the [README](../README.md#results) and in `PLAN_PERFORMANCE.md`.

### Test inside a game (K131, K132)

The title menu is a light workload. A pad script and a saved state bring a test into the game.

1. Write the pad script: `--press frame:button[+button][:frames]` for each input. The frame numbers are equal on the PC and on the board.
2. Run the game on the PC to the start of the test part. Add `--save-state <frame>:<file>` to save the state.
3. Record the VU programs of the test part on the PC:
   `PS2_VU_RECORD=<fork>/games/<game>/vu1 PS2_VU0_RECORD=<fork>/games/<game>/vu0 ps2run ... --load-state <file>`.
4. Compile the programs: `build/tools/vurecomp games/<game>/vu1 generated/<game> --vu0-dir games/<game>/vu0`.
5. Build the PC program and the aarch64 program again.
6. Copy the state file and the aarch64 program into the game directory of the NFS root.
7. Run the game on the board with `--load-state <file>` and the pad script.
8. Read the line `[vu1] Statically registered N compiled vector programs` of the log. Without the compiled programs the interpreter runs.

CAUTION: Do not put a state file, a record file or a picture of a game into a repository. They are game data.

A GS dump (`PS2_GS_DUMP`) of a run with `--load-state` contains the loaded state. `gsdcut.py <dump> <out> 0 1` cuts the state
and the first frame for a frame simulation with `gs_core_tb`.

## Homebrew programs on the board

The board boots entry 3 (NFS root of fpga-ps2). The runtime has no compiler on the board,
thus the PC builds all programs (`make homebrew`).

1. Copy the aarch64 programs into `/var/tmp/hb` of the NFS root:

       PLATFORM=zcu106 FLOW=recomp make board-stage

2. Log in on the console as root. Run the programs that `board-stage` shows:

       /var/tmp/hb/homebrew-board-run.sh 600 draw-cube draw-teapot

3. Compare the pictures of the board with the pictures of x86-64:

       PLATFORM=zcu106 FLOW=recomp make board-collect

The results of the last run are in `KNOWLEDGE.md` (K27).
