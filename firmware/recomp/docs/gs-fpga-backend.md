# FPGA GS backend of the runtime

Status: 2026-11-15 (PLAN M6). Author: Konstantin Schmidt (mr_pleasant@gmx.de), Company OHRZ. License MIT.

This document gives the study, the design and the tests of the FPGA GS backend (`PS2_GS=fpga`). Sections 2 to 5
give the design of 2026-11-08, before the first board run. The board results are in PLAN M6e, M6f and M6g
(KNOWLEDGE K77, K78, K80, K86). Section 7 gives the changes after the first board run.
The line numbers in section 2 refer to the fork pin `14665c7` (`_Checkouts/ps2-native-recomp`).

## 1. Goal

A recompiled homebrew program on the ZCU106 draws with the FPGA GS in place of the CPU GS of the runtime
(`gs_top` with `CORE_EN`, KNOWLEDGE K60, K65). The HDMI output shows the picture.

## 2. Study: the GS data paths in the fork

### 2.1 Where the data goes

All GIF data comes to one function, `gif::render`, on the render side. The tap interface (PLAN M5a) has its hook
there. Thus a backend sees the data of all three paths in the order of the CPU GS.

| Source | Function (file:line) | Path to the CPU GS |
|---|---|---|
| DMA channel 2 (GIF) | `dmac.cpp:100` `gif::transfer(3, ...)` | PATH3 |
| GIF FIFO write (0x10006000) | `hw.cpp:384` `gif::transfer(3, bytes, 1)` | PATH3 |
| VIF1 DIRECT and DIRECTHL | `vif.cpp:453` `gif::transfer(2, ...)` (`vif.cpp:452` is the dry scan) | PATH2 |
| VU1 XGKICK | `vu_micro.cpp:449`, `vu_micro.cpp:475` `gif::transfer(1, ...)` | PATH1 |
| MSKPATH3, PATH3 hold | `gif.cpp:267` `transfer`, `gif.cpp:326` `set_path3_masked` | data waits on the emulation side |
| Render queue | `gif.cpp:183` `out`, `gif.cpp:190` post `kGif`, `gs.cpp:1393` | render thread |
| Backend hook | `gif.cpp:261` `render`, `gif.cpp:262` `b->gif(path, data, qwc)` | before the CPU unpack |
| GIF reset (GIF_CTRL RST) | `gif.cpp:256` `render_reset`, `gif.cpp:257` `b->reset(gif)` | |
| GS reset | `gs.cpp:525` `render_reset` (memory to zero), `gs.cpp:542` `soft_reset` (CSR RESET) | `queue::kReset`, `kSoftReset` |
| SIGNAL, FINISH, LABEL | `gif.cpp:126` to `gif.cpp:133` scan on the emulation side, `gs.cpp:906` `signal`, `gs.cpp:895` `raise_finish` | not from the CPU GS |
| CSR, IMR, BUSDIR, SIGLBLID | `gs.cpp:1111` `read_privileged`, `gs.cpp:1121` `write_privileged`, `hw.cpp:289`, `hw.cpp:322`, `hw.cpp:354`, `hw.cpp:360` | registers of the runtime |
| PMODE, SMODE2, DISPFB, DISPLAY | `gs.cpp:1121` `write_privileged`, sent with each vsync (`tap::Vsync`) | `gs.cpp:1190` post `kVblank` |
| VSYNC interrupt | `system.cpp:393` `hw::vblank_start`, `hw.cpp:135` INTC bit 2, `hw.cpp:136` `gs::vblank`, `gs.cpp:1182` CSR VSINT | EE time, no wall clock (K23) |
| GS to host (TRXDIR 1) | `dmac.cpp:222`, `hw.cpp:370` `gs::read_image`, `gs.cpp:1037`, queue `kDownload` `gs.cpp:1417`, `gs.cpp:1072` `render_read_image` | reads `gs::memory()` |
| Local copy (TRXDIR 2) | `gs.cpp:873` `local_copy` (only if `cpu_raster()`) | CPU GS |
| Dump writer | `dump.cpp:40` `attach_from_environment`, called at `gs.cpp:517` | one backend slot |
| Picture for `--frames-dir` | `system.cpp:392` `dump_frame`, `gs.cpp:1253` `display` | reads `gs::memory()` |
| CPU raster switch | `gs.cpp:58` and `gs.cpp:61` `cpu_raster()` | GPU mode only |

Findings:

1. The runtime emulates all privileged registers and all GS events on the emulation side. The EE never reads a
   register of the GS backend. Thus the FPGA GS needs no CSR, IMR or event path to the EE.
2. The VSYNC interrupt of the EE comes from the EE time of the runtime. The FPGA vsync (`gs_vtimer`) is only for the
   pace of the board run.
3. The fork already has a switch for a renderer outside the CPU: `cpu_raster()` (`gs.cpp:58`). It stops the
   rasterizer, the IMAGE writes, the CLUT loads and the local copy. The GIF unpack and the registers of the CPU GS
   continue. The read of GS memory (TRXDIR 1) then uses `gs::memory()`. This is the minimum point for the FPGA.
4. A homebrew dump has no READ record, no path interleave and no GIF reset with an open tag (K62). The 13 dumps use
   PATH3, and draw-vu1 also uses PATH1.

### 2.2 What the FPGA GS supports today, and the gaps

| Function | Runtime needs | `gs_top` and `gsfpga` today | Gap and solution in the backend |
|---|---|---|---|
| GIF data, 3 paths | ordered stream, one unpack state for each path | one ring, path 3 only, one `gif_unpack` (K60) | No path field. The backend holds data of a path while another path has an open GIF tag. |
| MSKPATH3 | arbitration | done in `gif.cpp` before the hook | none |
| TRXDIR 0 | IMAGE | `gs_xfer` in `gs_core` | none |
| TRXDIR 1 | read of GS memory | no unit, `gs_core` flag 7 (`gs_core.vhd:83`) | GS memory is the DDR image at 0x70000000 (K66). The backend waits for GIF idle, flushes `gs_mem` and copies the source pages into `gs::memory()`. |
| TRXDIR 2 | local copy | no unit, flag 7 | The backend copies in `gs::memory()` and writes the destination pages back as IMAGE transfers. |
| GS reset | memory to zero | no clear register | IMAGE of 4 MiB zero (265216 quadwords), then CSR RESET |
| CSR RESET | drawing registers to zero, CLUT stays | CSR bit 9 resets `gs_core` and its GIF unpack (K60) | `gsfpga_gs_reset` after GIF idle. Not known: does the CLUT of `gs_core` stay? |
| GIF reset | paths forget the open packet | no register | Gap. The backend counts it and prints a message. Proposal: GIF_CTRL bit 1 "unpack reset". |
| SIGNAL, FINISH, LABEL | events for the EE | `gs_events` (K60) | not used (finding 1) |
| Display | PMODE, SMODE2, DISPFB, DISPLAY | `gs_pcrtc`, `gs_fbout`, START (K47, K55) | none. SMODE1, SYNCH and BGCOLOR are not in `tap::Vsync`. The CPU GS does not use them either. |
| HDMI | picture on the monitor | frame buffers 1280x720 XRGB8888, `gs_drmshow` copy (K67) and `--live` (K69) | DRM client in the backend through `gs_drm.c`: live mode in the PS2 mode of D7 (K69), copy mode as the fallback |
| Vsync for the pace | real time | `gs_vtimer`, VSYNC_COUNT. Bitstream 3: 59.83 Hz (K67, the 171 Hz fault is closed) | Default: no pace. Options: VSYNC_COUNT or a timer. |
| Saved state | memory and registers | no path | The backend writes all 512 pages and one A+D packet with the registers. The CLUT buffer is a gap. |
| Read of DDR | aligned access | device memory (finding below) | 64-bit aligned loads only |

Finding on the memory type: on arm64, `/dev/mem` always maps a region outside the linear map as Device-nGnRnE.
This is also true without `O_SYNC` (`phys_mem_access_prot`, `arch/arm64/mm/mmu.c` lines 99 to 107 of linux-xlnx 2025.2). The
`gs-memory` region has `no-map` (K66). Thus `GSFPGA_MAP_CACHED` of `gsfpga.c` has no effect there. Each ring store
and each read of GS memory is an uncached device access. An unaligned access gives a fault (the `devmem2` fault of
K67). The speed of the ring writes and of the DDR reads on the A53 is not measured.

## 3. Design

### 3.1 Selection at run time and the change in the fork

| Variable | Effect |
|---|---|
| `PS2_GS=fpga` | The FPGA GS draws. The CPU GS does not draw (`cpu_raster()` is false). |
| `PS2_GS=fpga-mirror` | The CPU GS draws. The FPGA GS gets the same stream. A check mode. |
| `PS2_GS=cpu` or not set | As before |

A build without `PS2_GS_FPGA_DIR` prints a message for `PS2_GS=fpga` and uses the CPU GS.
The ZynqMP build has no WebGPU (D13), thus `PS2_GS` has no other meaning there. In a WebGPU build, `PS2_GS=fpga`
sets the GPU mode to off (`gs.cpp:519`).

The change in the fork has 4 changed files and one new file:

| File | Change |
|---|---|
| `runtime/src/gs/tap.hpp` | `Backend::draws()`, `Backend::sync_memory()`, `g_backend_draws`, `make_fpga()` (+19, -2 lines) |
| `runtime/src/gs/dump.cpp` | `attach` sets `g_backend_draws`. `attach_from_environment` reads `PS2_GS` (+16 lines) |
| `runtime/src/gs/gs.cpp` | `cpu_raster()` also false when the backend draws. `display()` and a saved state call `sync_memory`. `state_loaded()` moves to the end of the load (+7, -3 lines) |
| `CMakeLists.txt` | Option `PS2_GS_FPGA_DIR`, `PS2_GS_REGS_DIR`: adds `fpga.cpp`, `gsfpga.c`, `gs_drm.c` (+13 lines) |
| `runtime/src/gs/fpga.cpp` | New: the backend (1055 lines at pin `3c4659d`), with a model of the register block (`PS2_GS_FPGA_MODEL`) |

The move of `state_loaded()` does not change the dump writer: the call stays in the same render step.

### 3.2 Stream and order

1. `gif()` receives the quadwords of one path before the CPU unpack.
2. The backend keeps one GIF tag walker for each path (the rules of `gif.cpp`, `scan`).
3. If another path has an open tag, the data waits in a queue. The queue keeps the order of arrival.
4. When no tag is open, the backend sends the queue first, then new data.
5. `gsfpga_gif_write` copies the data into the ring and writes GIF_WR_PTR after each copy.
6. If the ring is full, the writer waits for GIF_RD_PTR at most 2 s. Then the fallback starts (3.8).

GIF_WR_PTR moves with each call of `gif()`. The render queue gives one call for each DMA transfer, thus one register
write for each transfer. The backend does not wait for the FPGA, except at the sync points of 3.4.

### 3.3 Transfers that `gs_core` does not do

| Write | Action of the backend |
|---|---|
| TRXDIR with XDIR 1 | Send the stream up to this quadword. Wait for GIF idle. Flush `gs_mem`. Copy the source pages from DDR into `gs::memory()`. Then the CPU GS answers the read as before (`render_read_image`). |
| TRXDIR with XDIR 2 | Wait for the end of the GIF tag. Wait for GIF idle and flush. Copy the source and destination pages into `gs::memory()`. Do the copy (the rules of `local_copy`). Send each destination page as one IMAGE transfer of 64 x 32 pixels PSMCT32 with DBW 1. Send BITBLTBUF, TRXPOS and TRXREG of the stream again. |
| XDIR 2 in `fpga-mirror` | The CPU GS makes the copy. At the next call the backend sends the destination pages from `gs::memory()`. |

The page rule: one IMAGE transfer of 64 x 32 PSMCT32 pixels writes exactly one page of
8 KiB. The transfer uses DBP = page x 32 and DBW 1. The byte order in GS memory is the same for all formats, thus this write works for any format.
The source range of a transfer comes from the rule of `download_source` (`gs.cpp`, GPU path).

### 3.4 Sync model

| Event | Steps |
|---|---|
| GIF data | Write into the ring, move GIF_WR_PTR. No wait. |
| Vsync (`kVblank`) | 1. Pace (3.7, copy mode only). 2. Wait for the result of the frame of the last vsync (FRAME_DONE or FRAME_DROP). Live: ask for a page flip to its buffer (`gs_drm_flip`). Copy: give its buffer to the display thread. 3. Wait for GIF idle. 4. Write the changed display registers and the TV and PAL bits. 5. If PMODE EN1 or EN2 is 1: open the display at the first vsync, or open it again when the PAL bit changed (3.5). 6. Live: wait for the flip, or for one vblank (`gs_drm_wait`). 7. If PMODE EN1 or EN2 is 1, START one frame. |
| TRXDIR 1, `display()`, saved state | Wait for GIF idle, flush `gs_mem`, copy from DDR. |
| GS reset, CSR RESET | Wait for GIF idle, then the reset. |

The wait for GIF idle at the vsync makes sure that `gs_pcrtc` reads the memory after all data of the frame. The
emulation thread does not wait: the render queue holds the data of the next frame (32 MiB, `gs.cpp:1358`).
`gs_fbout` has two buffers. It writes the back buffer and changes FB_STATUS FRONT after the last B response (K55).

### 3.5 Display path

`PS2_GS_FPGA_SHOW` selects the display. The default is `live`. The backend uses `gs_drm.c` of fpga-ps2
(`gs_drm_find`, `gs_drm_set`, `gs_drm_live`, `gs_drm_flip`, `gs_drm_wait`), the same module as `gs_drmshow` and
`gsfpga_play --drm-live`. The display opens at the first vsync with a picture, because the PS2 mode is known only then.

| Mode | Steps | Evidence |
|---|---|---|
| `live` (default) | 1. `gs_drm_find` with the PS2 mode. 2. `gs_drm_live` makes one dumb buffer of 1280 x 1440 with two frame buffer objects, reads the physical address from debugfs and sets the mode. 3. FB_BASE0 and FB_BASE1 move into the dumb buffer. 4. After each complete frame: `gs_drm_flip` to the front buffer. 5. Before the next START: `gs_drm_wait`. | Method of `gs_drmshow --live` and `gsfpga_play --drm-live`: 600 flips, 0 errors on the board (K69). In the backend: NOT RUN. |
| `copy` (fallback) | The frame buffers stay in the reserved region (K66). A thread makes a dumb buffer of the mode (`gs_drm_find`, `gs_drm_set`) and copies the center of the front buffer into it with aligned 64-bit loads. | Method of `gs_drmshow` (K67). About 5 pictures in each second (K69). In the backend: NOT RUN. |
| `none` | No display. | |

The PS2 mode (PLAN D7): PAL 720x576@50, NTSC 640x480@60. The mode follows the PAL bit of the vsync. When the bit
changes, the backend closes the display (rule 5) and opens it again in the other mode. Thus an NTSC program shows at
60 Hz and a PAL program at 50 Hz. `PS2_GS_FPGA_MODE=WxH[@R]` selects one fixed mode. 720p gives no picture on this
HDMI design (K67).

Rules:

1. The live mode needs a mode that is not larger than the GS buffer (1280 x 720). The two PS2 modes are smaller.
2. The live open can fail (no debugfs, no address below 2 GiB, a mode that is too large). Then FB_BASE goes back to the
   reserved region and the backend uses the copy mode.
3. The region of the live buffers has the physical address only (`gsfpga_region_init` with no map). The backend never
   reads the live buffers.
4. In the live mode all DRM calls are in the render thread, together with the register accesses. The copy thread uses
   no register, it gets the front index from `vsync()`.
5. At the end and at a change of the PAL bit, the backend waits for the last frame and the open flip.
   Then it sets FB_BASE back to the reserved region. Then it closes the DRM device. Thus `gs_fbout` never writes into a released
   buffer.

Sync rule (K69): the backend starts the next frame only after `gs_drm_wait`. Then the display shows the front buffer,
and `gs_fbout` writes the other buffer. Thus there is no tear. The flip wait is also the pace of the live mode. Each
START waits for one vblank of the HDMI output (50 Hz for PAL, 60 Hz for NTSC). `PS2_GS_FPGA_PACE` has no effect in
the live mode.

### 3.6 Memory map

The backend uses the layout of K66 without change. The region stays device memory (decision of 2026-11-08, measure
the speed on the board first). GS memory 0x70000000 (4 MiB), GIF ring 0x70400000 (1 MiB).
Frame buffers from 0x70800000 in the copy mode (buffer 1 directly after buffer 0). Registers: the UIO device with the name `gs`, else
`/dev/mem` at 0xB0000000.

### 3.7 Pace

| `PS2_GS_FPGA_PACE` | Effect |
|---|---|
| not set | no wait. The runtime runs as fast as the A53 can (K27: slower than real time). |
| (live display) | the flip wait of 3.5 is the pace, the variable has no effect |
| `vsync` | Wait for the next change of VSYNC_COUNT (poll, 200 µs). If it does not change for 100 ms, the timer starts. |
| `timer` | Wait for the frame time (1001/60000 s NTSC, 1/50 s PAL) on the CPU clock. |

The UIO interrupt (IMR without VSMSK, IRQ_STATUS GS_PENDING) is an option for the vsync pace. The backend polls,
because the interrupt path is not tested on the board. Bitstream 3 gives the correct rate (59.83 Hz without
interlace, K67). The A53 is slower than real time for most programs (K27), thus the pace has an effect only for small
programs.

### 3.8 Fallbacks

| Case | Behaviour |
|---|---|
| No device, wrong ID, no `CORE_EN` | `make_fpga` returns nothing, the CPU GS draws. One message. |
| Ring timeout, GIF error, flush error | The FPGA GS stops. With `PS2_GS=fpga` the CPU GS draws from here on: `gs::memory()` gets the DDR content (without a flush), `g_backend_draws` goes to false. |
| TRXDIR 1 and 2 | CPU path of 3.3 |
| `PS2_GS_DUMP` with `PS2_GS=fpga` | One backend slot: the dump is not written (message). A tee backend is possible later. |
| Diagnosis | `PS2_GS=fpga-mirror PS2_GS_FPGA_COMPARE=N`: every N frames the backend compares the 4 MiB of DDR with `gs::memory()`. |

## 4. Files and tests

### 4.1 Files

| File | Content |
|---|---|
| `_Checkouts/ps2-native-recomp/runtime/src/gs/fpga.cpp` and the 4 changed files of 3.1 | The backend in the fork (MIT, PLAN D11 and D12) |
| `firmware/recomp/tools/gsfpga/gsfpga.c`, `gs_drm.c`, `firmware/recomp/hdl/gs/gs_regs.h` | The C library, the DRM module and the register map. The runtime build compiles them (`PS2_GS_FPGA_DIR`, `PS2_GS_REGS_DIR`). |
| `firmware/recomp/tools/gsfpga/test_fpga_backend.cpp` | Unit test: interleave, TRXDIR 1, TRXDIR 2, mirror, GIF reset, saved state, vsync, upload round trip, fallback |
| `firmware/recomp/tools/gsfpga/gsdump_cmp.py` | Compares the GIF stream, the vsync records and the resets of two GS dumps |
| `firmware/recomp/scripts/gs-fpga-relink.sh` | `make relink`: links each homebrew program again with the new runtime |
| `firmware/recomp/scripts/gs-fpga-case.sh` | Offline test of one homebrew program with the register model (5 steps) |

The copy mode is a small part of `fpga.cpp` that calls `gs_drm_find` and `gs_drm_set`. There is no second DRM
module.

### 4.2 Build and test procedures

1. Build the x86-64 and aarch64 runtimes with the backend and link the programs again:
   `PLATFORM=zcu106 FLOW=recomp make relink`. The output is `firmware/build/zcu106/recomp/relink/<arch>/ps2run-<sample>`.
2. Add offline tests: `RELINK_CASES="x86/gskit-basic aarch64/draw-vu1"` on the same command line.
3. Run `make test`. Step 9 compiles and runs the unit test against the x86-64 runtime (NOT RUN without this runtime).
4. Use `RECOMP_GS_FPGA=0` to build the runtime without the backend.

`make relink` needs the homebrew builds of `make homebrew` (`build/native-hb-<arch>-<sample>/libps2game.a` of the fork).
It does not recompile a game. The programs have no window (no SDL, no WebGPU).

The model of the register block reads the ring at once. It writes the ring content (GIF records), each CSR RESET
(RESET record) and each vsync (VSYNC record) as a GS dump. Thus the offline test compares what the FPGA would get with
the dump of the CPU GS.

| Test | Command | Result |
|---|---|---|
| x86-64 runtime and `ps2gsreplay` with the backend | `make relink` (target `x86-runtime`) | PASS, no new warning (the warnings of `gs.cpp` and `system.cpp` are also in the pin) |
| aarch64 runtime and the test programs of `make build` with the backend | `make relink`, `ninja` of `TEST_TARGETS` | PASS |
| Link of `ps2run` for 13 samples, x86-64 and aarch64 | `make relink` | 26 of 26 PASS |
| Unit test x86-64 | `make test` step 9 | PASS, 22 checks, tests 1 to 9 |
| Unit test aarch64 | `test_fpga_backend` linked with the aarch64 runtime, under qemu-aarch64 | PASS, 22 checks |
| Offline, x86-64, 2 samples | `make relink RELINK_CASES="x86/gskit-basic x86/draw-vu1"` | 18 of 18 PASS |
| Offline, x86-64 and aarch64, 7 samples (prototype, before the O11 change) | `gs-fpga-case.sh` | 63 of 63 PASS for each architecture |
| Mutations of the backend (prototype) | 7 mutations (no hold, copy inside the tag, page address, read range, no register restore, mirror upload, CLD mask) | 7 of 7 KILLED (version before the fallback and the display code) |
| Live and copy display, change of the PAL bit | needs DRM and the board | NOT RUN |

### 4.3 What the offline test proves

For gskit-basic, draw-vu1 (PATH1 and PATH3), libgs-doublebuffer, graph, gskit-clut, gskit-fb and draw-texture:

1. The patched runtime with `PS2_GS=cpu` gives a dump that is byte-equal to the dump of `make homebrew`, and the same
   frame hashes. The patch does not change the CPU path.
2. With `PS2_GS=fpga` (CPU GS off) and with `PS2_GS=fpga-mirror`, the ring gets the same bytes as the GIF records of
   the CPU dump. Each vsync record has the same payload at the same stream position. Each GS reset is at the same
   position.
3. The model dump with the zero clear, replayed by `ps2gsreplay`, gives the frame hashes of the live CPU run. Thus the
   display registers and the clear are correct for the CPU GS.
4. `--frames-dir` with `PS2_GS=fpga` runs to the end through `sync_memory` (the model has no drawing, the pictures are
   black).

### 4.4 Not proven on 2026-11-08 (NOT RUN at that time)

- Any run on the ZCU106: UIO, `/dev/mem`, the interrupt, the barriers, the DRM live and copy modes, the speed.
- The picture of the FPGA GS for a recompiled program. The FPGA gives the same picture as the CPU GS for a dump replay
  (K67). The ring stream is equal to the dump (4.3). The two facts together are evidence, not a hardware result.
- The speed of device memory writes into the ring and of DDR reads on the A53.
- Path interleave, TRXDIR 1, TRXDIR 2 and saved states with a real program (only the unit test, no homebrew sample has
  them).
- The CLUT after CSR RESET in `gs_core`.

## 5. Procedure for the first board test (done 2026-11-08, PLAN M6e)

1. Build: `PLATFORM=zcu106 FLOW=recomp make relink` (4.2).
2. Copy the programs of `relink/aarch64` and the game folders to `/var/tmp/hb` of the NFS root.
3. Connect the serial console and the HDMI monitor of the ZCU106.
4. Boot `zcu106_hdmi_gs` as in K67 with bitstream 3 and `video=HDMI-A-1:720x576@50`. Mount debugfs.
5. Run `PS2_GS=fpga-mirror PS2_GS_FPGA_COMPARE=60 PS2_GS_FPGA_SHOW=none ps2run ... --frames 600`.
6. Make sure that each compare line says "GS memory equal".
7. Run `PS2_GS=fpga ps2run ... --frames-dir <dir> --frame-at 15 --frame-every 60`.
8. Compare the hashes with `homebrew.sh compare` against x86.
9. Run `PS2_GS=fpga ps2run ...` without `--frames-dir`. Make sure that the log says "DRM live output" and look at
   the HDMI capture (720x576 for PAL, 640x480 for NTSC). At the end, make sure that the log gives 0 errors of the
   page flip.
10. Run step 9 again with `PS2_GS_FPGA_SHOW=copy` (fallback).
11. Record the time for each frame (`PS2_TIME`) for the CPU GS and for the FPGA GS.

## 6. Decisions and open questions

Decisions (2026-11-08):

| Item | Decision |
|---|---|
| Place of `fpga.cpp` | In the fork (MIT, PLAN D11 and D12). It uses `gs::g_state`, `gs::address32` and `gs::read_pixel`. |
| Build of the programs | `make relink` in place of a hook for CMake arguments in `port.sh` |
| Memory type (O9) | Keep the device memory of the `no-map` region. Measure the ring writes on the board. |
| Display mode (O11) | The live mode follows the PAL bit: PAL 720x576@50, NTSC 640x480@60 (D7) |

Open questions of 2026-11-08, closed:

1. The CLUT of `gs_core` after CSR RESET: closed by M6f and O12 (generic `KEEP_CBP`, K79).
2. GIF_CTRL bit 1 "unpack reset" and a memory clear in `gs_top`: done in M6f (K79, K80). The backend uses
   `gsfpga_gif_unpack_reset` and `gsfpga_mem_clear`.

## 7. Changes after the first board run

| Change | Effect | Evidence |
|---|---|---|
| UIO rearm in `gsfpga.c` | The first wait enables the interrupt line | K77 (board) |
| CSR spin skip (fork, `hw::read_gs_csr`) | The runtime skips the gsKit wait loop on GS CSR, cycle-exact | K78 (board) |
| GIF unpack reset and memory clear (M6f) | Replace the message and the zero upload of 4 MiB of 3.3 and 2.2 | K79 (simulation), K80 (board) |
| `PS2_GS_FPGA_ASYNC=1` | The vsync does not wait for GIF idle. A LABEL fence and a present thread do the display steps of 3.4 | K173 (board) |
| `PS2_GS_FPGA_SHOW=none` | Use it for a measurement run when an HDMI monitor is connected. Else the page flip can stop the run | K151 (board) |
