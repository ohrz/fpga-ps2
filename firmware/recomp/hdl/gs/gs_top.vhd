-------------------------------------------------------------------------------
-- Title      : Top level of the FPGA GS with an optional drawing core (PLAN M5ag)
-- File       : gs_top.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-08
-------------------------------------------------------------------------------
-- Description:
-- This unit joins the finished GS units: gs_regs, gs_gifdma, gs_memarb, gs_mem,
-- gs_pcrtc and gs_fbout. The video timer gs_vtimer is optional (generic VT_ENABLE).
-- The drawing core gs_core is optional (generic CORE_EN).
-- One clock domain (clk). The reset is synchronous and active high.
--
-- Data flow:
--   Linux (AXI4-Lite) -> gs_regs -> the configuration of all units.
--   GIF ring in DDR -> gs_gifdma -> gs_core (CORE_EN = true) or o_gif_* (quadwords for an outside core).
--   Core write and read port -> gs_memarb (client 1 and 2) -> gs_mem -> DDR (MEM_ONCHIP = false),
--     or -> gs_pcache -> URAM and BRAM, with the DDR region as backing store (MEM_ONCHIP = true).
--   gs_pcrtc reads the GS memory through gs_memarb (client 0, MEM_VAR = true).
--   gs_pcrtc pixel stream -> gs_fbout -> frame buffer in DDR -> DRM plane.
--
-- Clients of gs_memarb:
--   0 display (gs_pcrtc)   1 core write port   2 core read port   3 host
-- The host client is a port of this unit (i_host_*). A wrapper that has no
-- host access ties i_host_valid to '0'.
--
-- Drawing core (generic CORE_EN, default false):
--   CORE_EN = false: the unit is the same as before. The core is outside. The ports o_gif_*, i_gif_ready,
--     i_core_idle, i_core_signal, i_core_finish, i_core_sig_*, i_core_wr_* and i_core_rd_* connect it.
--     CORE_STATUS in gs_regs reads 0.
--   CORE_EN = true: gs_core and gs_events are inside. The ports i_gif_ready, i_core_idle, i_core_signal,
--     i_core_finish, i_core_sig_*, i_core_wr_* and i_core_rd_* have no function. o_gif_valid and o_gif_data
--     still show the quadword of gs_gifdma (a monitor can use them). o_core_wr_ready, o_core_rd_ready and
--     o_core_rd_rvalid show the handshakes of client 1 and 2.
--     GIF path: gs_gifdma -> gs_core (i_valid, o_ready, PATH3 as i_path). The core takes one quadword in a
--       clock if o_ready is '1'. The ring is the GIF DMA channel, thus PATH3. PATH1 and PATH2 are not in this unit.
--       gs_events stops the stream (i_valid '0') if its event queue is nearly full.
--     Write port of gs_core -> client 1 (word address, data, byte enable and nibble mask). gs_memarb and gs_mem
--       give i_nmask to the cache. The 4-bit and 24-bit writes of the core need it. The core keeps o_mem_valid
--       and its data while o_ready of the client is '0'.
--     Read port of gs_core -> client 2. The responses come in the order of the requests and later than the request
--       (4 clocks or more, a miss waits for the DDR). The core accepts any latency. The read data of all clients
--       is one vector (o_rdata of gs_memarb), valid with the o_rvalid bit of the client. The core keeps o_rd_valid,
--       but it can change o_rd_addr while the client is not ready (texel read and pixel read share the port, the pixel
--       read has priority). This is correct, because both units count the request at the clock edge of valid and ready.
--     Order of memory accesses: gs_core starts a read after the write handshake of all earlier writes
--       that it needs (K57 rule). The display reads through the same cache as the core. A host read of the DDR
--       needs a flush (MEM_CTRL) first.
--     Texture cache: gs_core has a texture cache (gs_texc). It sees the writes of the core write port. Each write
--       handshake of client 3 (host port or memory clear) makes all its lines invalid (i_tc_inval). The display
--       client only reads. Thus the cache sees all writes into the GS memory (KNOWLEDGE K94).
--     Events: gs_events gives SIGNAL, FINISH and the SIGLBLID update (see gs_events). gs_core has no outputs for
--       them. FINISH comes when the core is idle after the write.
--     CORE_STATUS (gs_regs): o_flags of gs_core (sticky), o_idle and PRESENT = 1.
--     PERF_CORE (gs_regs): the performance counters of gs_core (i_perf_sel, o_perf). MEM_ACCESS to MEM_FILL:
--       the counters of gs_mem (also on the ports o_cnt_*). Without the core, PERF_CORE reads 0.
--     GS reset: the register bit CSR.RESET (pulse o_gs_reset) resets gs_core, gs_events and the unpack state of
--       the core. The software must stop the ring (GIF_CTRL) and wait for GIF idle before it writes CSR.RESET.
--       A reset while a primitive is in progress, or while a read is open, gives wrong data. A reset of this
--       unit (rst) resets all units.
--     GIF unpack reset: the register bit GIF_CTRL.UNPACK_RESET (pulse) resets only the GIF unpack state (the open
--       GIF tag) of gs_core (i_gif_reset) and of gs_events (i_gif_reset). The drawing registers, the FIFO of the core
--       and the event queue do not change. This is the GIF reset of the CPU GS (gif.cpp, render_reset). In the clock
--       of the pulse the unit gives no quadword to the core (gif_unpack loses a quadword in the clock of its reset).
--       The software waits for GIF idle before it writes the bit. Then no quadword of the ring is in the unit.
--
-- AXI masters (decision): the unit has three separate AXI4 master ports. Each
-- port has its own prefix. The block design joins them in an interconnect.
--   m_gif_axi_*  read only    gs_gifdma, the GIF ring (128 bit)
--   m_mem_axi_*  read + write gs_mem, the GS memory (128 bit, 4 MiB at GS_MEM_BASE)
--   m_fb_axi_*   write only   gs_fbout, the frame buffer (128 bit)
-- Reason: each unit has its own burst rules and its own latency. One shared
-- port in the top level would need an arbiter and would give no gain. The
-- interconnect of the block design does the same work with the standard IP.
-- The units use no AXI ID. The top level ties the cache, protection, lock and
-- QoS signals (generic AXI_CACHE, protection 000, no lock, QoS 0). The names
-- follow the standard AXI port names with the prefix of the interface.
--
-- Register path (all values from gs_regs):
--   GIF_CTRL, GIF_BASE, GIF_SIZE and GIF_WR_PTR drive gs_gifdma. GIF_RD_PTR and
--     the status come from it.
--   FB_BASE0 and FB_BASE1 drive gs_fbout. FB_STATUS and FB_COUNT come from it.
--   MEM_CTRL gives the flush pulse for gs_memarb. MEM_STATUS shows the flush
--     state, and the error flag of gs_memarb or of the AXI port of gs_mem.
--     Both flags are sticky in their unit. A write of 1 to MEM_STATUS bit 1 gives
--     one pulse that clears both flags (gs_regs o_mem_err_clr to i_err_clr of
--     gs_memarb and gs_mem). A new error in the clock of the pulse stays set.
--   PMODE, SMODE2, DISPFB1, DISPFB2, DISPLAY1, DISPLAY2, TV and PAL drive
--     gs_pcrtc. DISP_CTRL START gives the start pulse. With AUTO, a vsync event
--     gives the start pulse.
--   The other privileged registers (SMODE1, SRFSH, SYNCH1, SYNCH2, SYNCV, EXTBUF,
--     EXTDATA, EXTWRITE, BGCOLOR, BUSDIR, SIGLBLID) are outputs of this unit.
--     No unit uses them yet.
--
-- Video events (the signals ev_vsync, ev_hsint and ev_field):
--   VT_ENABLE = false (default): the events come from the ports. i_vsync is a
--     pulse of one clock for each video frame. A wrapper must bring it into the
--     clock domain of clk. i_hsint is the HSINT pulse and i_field is the FIELD
--     level. The port i_ext_vsync and the register bit EXT_VSYNC have no function.
--   VT_ENABLE = true: the unit gs_vtimer makes the events. The ports i_vsync,
--     i_hsint and i_field have no function. The generic VT_CLK_HZ gives the clock
--     frequency to gs_vtimer (see gs_vtimer for the range). gs_vtimer gets the PAL
--     bit of gs_regs (DISP_CTRL bit 2) and the INT bit (SMODE2 bit 0). It takes both
--     values at each vsync.
--     The register bit EXT_VSYNC (DISP_CTRL bit 4, reset value 0) selects the mode.
--     Mode A (EXT_VSYNC = 0): internal timer at the PS2 line rate.
--     Mode B (EXT_VSYNC = 1): the vsync comes from the asynchronous input
--       i_ext_vsync. gs_vtimer makes the hsync pulses after each vsync.
--     The bit is a register in the domain of clk. i_ext_vsync can be asynchronous:
--     gs_vtimer synchronizes it. A change of the bit restarts the timer (see
--     gs_vtimer). A reset gives mode A. A write to DISP_CTRL changes the bit
--     together with TV, PAL and AUTO.
--   The vsync event goes to gs_regs as the vsync event (AUTO start of the
--   display) and as the VSINT event. A counter in this unit counts the vsync
--   pulses (VSYNC_COUNT). The hsint event is HSINT and the field value is FIELD
--   (CSR bit 13).
--   gs_fbout gives the frame done and the frame drop pulse.
--   i_core_signal and i_core_finish (pulses) are the SIGNAL and FINISH events
--     of the core. i_core_sig_we, i_core_sig_data and i_core_sig_mask update
--     SIGLBLID. i_edwint is an input for a later video timing. All of these
--     inputs have the default '0'.
--   o_irq is the interrupt of gs_regs (registered, one clock delay).
--   o_gs_reset is the pulse of the CSR RESET bit for the core and its wrapper.
--   o_gif_unpack_reset is the pulse of the GIF_CTRL bit UNPACK_RESET (for an outside core, CORE_EN = false).
--   The unit does not use it for its own units. The reset of gs_gifdma must
--   come with an idle AXI bus. Use GIF_CTRL to abort the transfer.
--
-- GIF idle (value of GIF_STATUS bit 0 and of the GIF idle interrupt): the value is
-- '1' if gs_gifdma has stopped (no enable, no open burst), or if the ring is empty
-- (read pointer = write pointer) and i_core_idle is '1'. The value must be true
-- for 4 clocks before it changes to '1'. This covers the time between the last
-- quadword that the core takes and the clock where i_core_idle becomes '0'. The
-- value changes to '0' without delay if the write pointer changes. The default of
-- i_core_idle is '1'. Connect the o_idle output of the core to it.
-- With CORE_EN = true the idle value of gs_core is used, and the event queue of gs_events must be empty too.
--
-- Display chain: gs_pcrtc runs one frame for each start pulse. gs_fbout writes the
-- frame. A start pulse while gs_pcrtc is busy has no effect. A start pulse while
-- gs_fbout is still busy gives a dropped frame (FB_COUNT, IRQ_STATUS). The bit
-- DISP_STATUS.BUSY is '1' while gs_pcrtc or gs_fbout is busy. The output o_ready
-- of gs_fbout drives i_ready of gs_pcrtc (generic STALL_EN, default true). Thus
-- gs_pcrtc waits when the line buffer of gs_fbout is full, and no frame drops
-- because the frame buffer port is slow. A slow port makes the frame time longer.
-- With STALL_EN = false, i_ready is '1' and gs_fbout drops a frame if the line
-- buffer is full (see gs_fbout).
--
-- Memory clear (MEM_CTRL bit CLEAR, pulse): the clear engine of this unit writes the value 0 to CLR_WORDS
-- words of the GS memory (word addresses 0 to CLR_WORDS - 1, default all 4 MiB). It uses client 3 of
-- gs_memarb (the host client) with full words (byte enable 1111, nibble mask FF). Thus gs_mem takes each
-- line without a read of the DDR (write-validate) and the cache stays coherent: all clients see the zeros
-- at once, the DDR gets them with the write-back or with a flush. The engine gives one request in each
-- clock while gs_memarb is ready. MEM_STATUS.CLEAR_BUSY is '1' from the clock after the pulse to the last
-- handshake. Then a pulse sets MEM_STATUS.CLEAR_DONE. A pulse while the engine is busy has no effect.
-- While the engine is busy, the host port is blocked (o_host_ready is '0'). A host read that the arbiter
-- took before the clear gives its response as usual. The order at gs_mem is the order of the handshakes:
-- a request of the core or of the display after CLEAR_DONE sees the zeros. The software starts the clear
-- only when GIF idle is '1'. Else core writes and the clear writes mix. A display frame during the clear
-- shows a part of the zeros.
--
-- GS memory (generic MEM_ONCHIP, default false):
--   MEM_ONCHIP = false: gs_mem, a cache of 64 KiB (SET_BITS) in front of the DDR region.
--   MEM_ONCHIP = true: gs_pcache, a page cache of PC_NU frames in URAM and PC_NBR frames in BRAM (8 KiB each,
--     default 384 + 64 = 3.5 MiB) with PC_NB banks and PC_RD_PIPE extra read registers. A hit takes
--     2 + PC_RD_PIPE clocks (gs_mem: 2), but a miss happens only for a page that is not on chip (8 KiB, about
--     512 clocks plus the AXI latency). The DDR region at GS_MEM_BASE stays the backing store.
--   Both units have the same ports. MEM_CTRL FLUSH writes all dirty data to the DDR region in both cases.
--   Thus the host read path does not change: after FLUSH_DONE the DDR region holds the full GS memory.
--   The counters of gs_pcache count pages (misses, write-backs, fills), the counters of gs_mem count lines.
--
-- Status outputs: o_mem_idle (the memory unit has no request and no AXI transfer) and the
-- four counters of the memory unit.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_top is
  generic (
    -- frame buffer output (gs_fbout)
    FB_W         : positive := 1280;                     -- pixels in a row of the frame buffer, multiple of 4
    FB_H         : positive := 720;                      -- rows of the frame buffer
    STRIDE_BYTES : positive := 5120;                     -- bytes from row to row, multiple of 16
    H_REP        : positive range 1 to 2 := 1;           -- repeat of each pixel
    V_REP        : positive range 1 to 2 := 1;           -- repeat of each row
    MAX_W        : positive := 640;                      -- largest picture width, multiple of 4
    LINES        : positive := 8;                        -- rows in the line buffer of gs_fbout
    STALL_EN     : boolean := true;                      -- true: gs_fbout stalls gs_pcrtc, false: a full line buffer drops the frame
    -- display read (gs_pcrtc)
    PCRTC_FIFO   : positive := 16;                       -- pixel FIFO depth, see gs_pcrtc
    -- GS memory (gs_mem)
    SET_BITS     : natural range 4 to 8 := 6;            -- 2**SET_BITS sets of the cache
    GS_MEM_BASE  : std_logic_vector(31 downto 0) := x"00000000";   -- AXI address of the GS memory
    -- GS memory on chip (gs_pcache)
    MEM_ONCHIP   : boolean := false;                     -- true: gs_pcache, false: gs_mem
    PC_NU        : natural range 0 to 512 := 384;        -- frames (8 KiB) in URAM
    PC_NBR       : natural range 0 to 512 := 64;         -- frames (8 KiB) in BRAM
    PC_NB        : positive := 4;                        -- banks of gs_pstore: 2, 4, 8 or 16
    PC_RD_PIPE   : natural range 0 to 4 := 1;            -- extra read registers of gs_pstore
    PC_UCAS      : natural := 0;                         -- URAM blocks in one cascade chain of gs_pstore, 0: all
    -- GS memory on chip with 4 pixel lanes (gs_quad_path, see "Quad memory" below)
    MEM_QUAD     : boolean := false;                     -- true: gs_quad_path (PC_NU + PC_NBR frames, PC_NB banks: 4 or 8)
    QTEX         : boolean := true;                      -- with MEM_QUAD: textured triangles as quads (gs_tri_qtex)
    -- GIF ring reader (gs_gifdma)
    GIF_BURST    : natural range 1 to 16 := 16;          -- beats in a burst
    GIF_FIFO     : natural range 2 to 1024 := 32;        -- quadwords in the FIFO
    -- video timer (gs_vtimer)
    VT_ENABLE    : boolean := false;                     -- true: gs_vtimer makes vsync, hsint and field
    VT_CLK_HZ    : positive range 100_000 to 1_000_000_000 := 250_000_000;   -- frequency of clk for gs_vtimer
    -- drawing core
    CORE_EN      : boolean := false;                     -- true: gs_core and gs_events are inside (see Drawing core)
    TEX_COMPACT  : boolean := false;                     -- true: compact bilinear filter of gs_core (16 clocks instead of 51)
    LIN_FIXED    : boolean := false;                     -- true: fixed point bilinear filter of gs_core (4 clocks, PLAN D17)
    LIN_DIRECT   : boolean := false;                     -- true: bilinear items of gs_core go to the texture unit with their words
    LIN_FASTSUB  : boolean := false;                     -- true: integer path for u - 0.5 in the bilinear address unit (needs LIN_DIRECT)
    LIN_SHORT    : boolean := false;                     -- true: short decode and TFX stages of the bilinear path
    PIX_SHORT    : boolean := false;                     -- true: gs_pixel of gs_core with 5 clocks
    SB_FAST      : boolean := false;                     -- true: short release of the word scoreboard of gs_core
    FAST_FP      : boolean := false;                     -- true: FAST fp32 units in gs_tri_stq and gs_sprite_uv of gs_core
    TEX_HUM      : boolean := false;                     -- true: texture cache with hit under miss (gs_texc_hum) in gs_core
    TRI_COV      : boolean := false;                     -- true: gs_tri_cov gives the triangle positions (8 in each clock)
    -- true (PLAN_PERFORMANCE S2): a fill of the texture cache of gs_core is one line read of 16 words on the line
    -- lane of gs_pcache. Used only with MEM_ONCHIP = true, MEM_QUAD = false and PC_NB = 4. Not with TEX_HUM.
    TEX_LINE     : boolean := false;
    PERF_CLASS   : boolean := false;                     -- true: class counters of gs_core (a measurement build)
    -- true (PLAN_PERFORMANCE S4): the frame word and the Z word of a pixel go to gs_pcache in one clock (second
    -- write port of gs_core, second write lane of gs_pcache). Used only with MEM_ONCHIP = true and MEM_QUAD = false.
    -- Not with TEX_HUM.
    DUAL_WR      : boolean := false;
    -- true (PLAN_PERFORMANCE S4 part 2): gs_tile of gs_core draws a SPRITE without texture in tiles of 8 pixels
    -- (tile lane of gs_pcache). Used only with MEM_ONCHIP = true, MEM_QUAD = false and PC_NB = 4. Not with TEX_HUM.
    TILE         : boolean := false;
    -- true (PLAN_PERFORMANCE S5): gs_tri_dda gives the attributes of a triangle (integer planes). Needs MEM_QUAD = false.
    TRI_FIXED    : boolean := false;
    -- true (PLAN_PERFORMANCE S5): gs_ttile and gs_tile of gs_core draw a TRIANGLE with the bilinear filter in tiles
    -- (2 texture lanes). Used only with TILE, TRI_FIXED, TEX_LINE, LIN_FIXED, LIN_DIRECT, LIN_SHORT and LIN_FASTSUB.
    TTILE        : boolean := false;
    -- true (PLAN_PERFORMANCE S6): a SPRITE with texture goes through gs_tri_dda (integer planes, the CPU GS with
    -- PS2_GS_SPR_FIXED = 1). Used only with TTILE.
    SPR_FIXED    : boolean := false;
    -- true (PLAN_PERFORMANCE S7): a TRIANGLE without texture goes through the tile path of gs_ttile. Used only with
    -- TTILE.
    TT_NOTEX     : boolean := false;
    -- true (PLAN_PERFORMANCE S7): a TRIANGLE with texture and the nearest filter goes through the tile path of
    -- gs_ttile. With SPR_FIXED, a SPRITE with the nearest filter also uses it. Used only with TTILE.
    TT_NEAR      : boolean := false;
    -- number of texture lanes of gs_ttile (PLAN_PERFORMANCE S8): 2 or 4. The tile path issues a maximum of
    -- TT_LANES pixels with texture in one clock. Used only with TTILE.
    TT_LANES     : positive := 2;
    -- true (PLAN_PERFORMANCE S9a): chain of tile triangles with the same context (generic CHAIN of gs_core). Used
    -- only with TTILE.
    TT_CHAIN     : boolean := false;
    -- true (PLAN_PERFORMANCE S9b): setup pipe of the tile chain (generic TT_PIPE of gs_core). Used only with TT_CHAIN.
    TT_PIPE      : boolean := false;
    -- true (KNOWLEDGE K161): overlap rule of a SPRITE with the sprite rectangle (generic OVL_RECT of gs_core)
    OVL_RECT     : boolean := false;
    -- true (KNOWLEDGE K172): prefetch of the next line in the texture cache of the pixel path (generic TEX_PREF)
    TEX_PREF     : boolean := false;
    -- > 0 (PLAN_PERFORMANCE G8): look ahead of TEX_LOOK quads and a write update that can wait in the texture cache
    -- of the pixel path (generic TEX_LOOK of gs_core)
    TEX_LOOK     : natural := 0;
    -- (KNOWLEDGE K175): 2 ** TT_SET_BITS sets in the cache of each texture lane (generic TT_SET_BITS of gs_core)
    TT_SET_BITS  : natural range 2 to 7 := 5;
    -- true (KNOWLEDGE K182): the tile path also takes a frame in PSMCT16 or PSMCT16S (generic TT_CT16 of gs_core)
    TT_CT16      : boolean := false;
    -- true (KNOWLEDGE K182): prefetch in the cache of each texture lane (generic TT_PREF of gs_core)
    TT_PREF      : boolean := false;
    -- (KNOWLEDGE K183): look ahead quads of each texture lane, 0 is off (generic TT_LOOK of gs_core)
    TT_LOOK      : natural := 0;
    -- true (KNOWLEDGE K184): line buffer of each texture lane (generic TT_SBUF of gs_core, needs TT_LOOK > 0)
    TT_SBUF      : boolean := false;
    -- true (KNOWLEDGE K188): gs_xfer writes 4 pixels in each clock for aligned PSMT4 transfers (generic XF_GROUP
    -- of gs_core)
    XF_GROUP     : boolean := false;
    -- true (KNOWLEDGE K196): the checks of gs_tile for a textured SPRITE use its rectangle (generic TT_SBOX of gs_core)
    TT_SBOX      : boolean := false;
    -- true (KNOWLEDGE K200): the faster setup of gs_tri_dda (generic TT_SUFAST of gs_core)
    TT_SUFAST    : boolean := false;
    -- true (KNOWLEDGE K200): a second gs_tri_cov for the queued triangle (generic TT_COV2 of gs_core)
    TT_COV2      : boolean := false;
    -- true (KNOWLEDGE K256): gs_tile copies the texels of a SPRITE that has a scale of 1 (generic TCOPY of gs_core)
    TCOPY        : boolean := false;
    -- true (KNOWLEDGE K263): early Z test of each tile record in gs_ttile (generic TT_ZPRE of gs_core)
    TT_ZPRE      : boolean := false;
    TT_ZPART     : boolean := false;
    -- structure of the read request of gs_tile, the same decisions for 0 to 2 (M14-T1)
    TILE_RQ      : natural range 0 to 2 := 0;
    -- true (KNOWLEDGE K266): gs_tri_cov scans in each tile line only the columns of the triangle (generic TT_SPAN of gs_core)
    TT_SPAN      : boolean := false;
    -- true (KNOWLEDGE K232): a PRIM write with the same value does not end a tile chain (generic CH_PRIM of gs_core)
    CH_PRIM      : boolean := false;
    -- true (KNOWLEDGE K233): aligned PSMCT32 IMAGE transfers through the tile lane (generic XF_TILE of gs_core)
    XF_TILE      : boolean := false;
    -- faster tile chain (KNOWLEDGE K239): sum of 1 (early plane copy), 2 (short decision), 4 (pops with a queued
    -- triangle). Generic CH_FAST of gs_core. Needs TT_CHAIN and TT_PIPE.
    CH_FAST      : natural range 0 to 7 := 0;
    -- true (PLAN_PERFORMANCE, VU1): vu1_port is between gs_gifdma and gs_core. It executes the VU1 commands of the
    -- ring (vu1_core inside) and gives the PATH1 packets to gs_core. Needs CORE_EN and the clock vclk.
    VU1_EN       : boolean := false;
    -- depth of the PATH1 FIFO of vu1_port: 2 ** VU_PF_LOG2 quadwords (only with VU1_EN)
    VU_PF_LOG2   : positive := 11;
    VU_PF_REG    : boolean := false;                     -- output register of this FIFO (M14-T1d)
    -- true (KNOWLEDGE K171, only with VU1_EN): overflow ring of the PATH1 FIFO in DDR (vu_p1ddr, AXI master m_p1_axi),
    -- 2 ** VU_P1_LOG2_BLK blocks of 256 bytes at VU_P1_BASE
    VU_P1_DDR      : boolean := false;
    VU_P1_BASE     : std_logic_vector(31 downto 0) := x"71000000";
    VU_P1_LOG2_BLK : positive := 16;
    -- true (KNOWLEDGE K194, only with VU1_EN): DATA commands write while a VU1 program runs (DOVL of vu1_port)
    VU_DOVL        : boolean := false;
    -- true (KNOWLEDGE K202, needs VU_DOVL): two VU1 cores with speculation (DUAL of vu1_port, vu1_dual)
    VU_DUAL        : boolean := false;
    -- faster VU1 core (KNOWLEDGE K243, K244, K249, K251 to K253): the sum of 1 (vu_fmac with 4 clocks), 2 (divide unit
    -- with radix 4), 4 (flag words), 8 (EFU), 16 (wait after ILW), 32 (VF hazards for each lane) and 64 (early MAC and
    -- the lookup for the next pair, K281), VFAST of vu1_port
    VU_FAST        : natural range 0 to 255 := 0;
    -- pass buffer of vu1_port (KNOWLEDGE K292, needs VU_DOVL, not VU_DUAL): 0 off, else 2 ** VU_PB_LOG2 - 1 quadwords
    VU_PB_LOG2     : natural := 0;
    -- memory clear (MEM_CTRL bit CLEAR)
    CLR_WORDS    : positive range 1 to 2 ** 20 := 2 ** 20;  -- words that the clear writes (2**20 = 4 MiB)
    -- AXI
    AXI_CACHE    : std_logic_vector(3 downto 0) := "0011"   -- ARCACHE and AWCACHE of the three masters
  );
  port (
    clk               : in  std_logic;
    rst               : in  std_logic;                   -- synchronous, active high
    -- VU clock (only with VU1_EN): clk divided by 2, the edges are aligned with clk (vu_xfifo has the rules)
    vclk              : in  std_logic := '0';
    -- AXI4-Lite slave: the register block (gs_regs.h is the map)
    s_axi_awaddr      : in  std_logic_vector(11 downto 0);
    s_axi_awvalid     : in  std_logic;
    s_axi_awready     : out std_logic;
    s_axi_wdata       : in  std_logic_vector(31 downto 0);
    s_axi_wstrb       : in  std_logic_vector(3 downto 0);
    s_axi_wvalid      : in  std_logic;
    s_axi_wready      : out std_logic;
    s_axi_bresp       : out std_logic_vector(1 downto 0);
    s_axi_bvalid      : out std_logic;
    s_axi_bready      : in  std_logic;
    s_axi_araddr      : in  std_logic_vector(11 downto 0);
    s_axi_arvalid     : in  std_logic;
    s_axi_arready     : out std_logic;
    s_axi_rdata       : out std_logic_vector(31 downto 0);
    s_axi_rresp       : out std_logic_vector(1 downto 0);
    s_axi_rvalid      : out std_logic;
    s_axi_rready      : in  std_logic;
    -- interrupt, reset pulse and video event
    o_irq             : out std_logic;
    o_gs_reset        : out std_logic;                   -- one clock pulse (CSR RESET)
    o_gif_unpack_reset : out std_logic;                  -- one clock pulse (GIF_CTRL bit UNPACK_RESET)
    i_vsync           : in  std_logic := '0';            -- pulse, one clock for each frame (VT_ENABLE = false)
    -- GIF quadword stream for the core
    o_gif_valid       : out std_logic;
    i_gif_ready       : in  std_logic;
    o_gif_data        : out std_logic_vector(127 downto 0);
    i_core_idle       : in  std_logic := '1';            -- o_idle of the core
    -- events of the core (pulses)
    i_core_signal     : in  std_logic := '0';
    i_core_finish     : in  std_logic := '0';
    i_core_sig_we     : in  std_logic_vector(1 downto 0) := "00";   -- 0: SIGID, 1: LBLID
    i_core_sig_data   : in  std_logic_vector(31 downto 0) := (others => '0');
    i_core_sig_mask   : in  std_logic_vector(31 downto 0) := (others => '0');
    -- video events (VT_ENABLE = false): HSINT pulse and FIELD level. EDWINT has no timer.
    i_hsint           : in  std_logic := '0';
    i_edwint          : in  std_logic := '0';
    i_field           : in  std_logic := '0';
    -- video timer (VT_ENABLE = true). The mode select is the bit EXT_VSYNC of DISP_CTRL.
    i_ext_vsync       : in  std_logic := '0';            -- asynchronous vsync of the video timing (mode B)
    -- core write port, client 1 of gs_memarb (write only)
    i_core_wr_valid   : in  std_logic := '0';
    o_core_wr_ready   : out std_logic;
    i_core_wr_addr    : in  std_logic_vector(19 downto 0) := (others => '0');
    i_core_wr_data    : in  std_logic_vector(31 downto 0) := (others => '0');
    i_core_wr_be      : in  std_logic_vector(3 downto 0) := "1111";
    i_core_wr_nmask   : in  std_logic_vector(7 downto 0) := x"FF";
    -- core read port, client 2 of gs_memarb (read only, the answers come in order)
    i_core_rd_valid   : in  std_logic := '0';
    o_core_rd_ready   : out std_logic;
    i_core_rd_addr    : in  std_logic_vector(19 downto 0) := (others => '0');
    o_core_rd_rvalid  : out std_logic;
    -- host word port, client 3 of gs_memarb
    i_host_valid      : in  std_logic := '0';
    o_host_ready      : out std_logic;
    i_host_we         : in  std_logic := '0';
    i_host_addr       : in  std_logic_vector(19 downto 0) := (others => '0');
    i_host_wdata      : in  std_logic_vector(31 downto 0) := (others => '0');
    i_host_be         : in  std_logic_vector(3 downto 0) := "1111";
    i_host_nmask      : in  std_logic_vector(7 downto 0) := x"FF";
    o_host_rvalid     : out std_logic;
    -- read data of all clients (valid with o_core_rd_rvalid or o_host_rvalid)
    o_mem_rdata       : out std_logic_vector(31 downto 0);
    -- status of the GS memory
    o_mem_idle        : out std_logic;
    o_cnt_access      : out std_logic_vector(31 downto 0);
    o_cnt_miss        : out std_logic_vector(31 downto 0);
    o_cnt_wb          : out std_logic_vector(31 downto 0);
    o_cnt_fill        : out std_logic_vector(31 downto 0);
    -- privileged registers that no unit uses yet
    o_smode1          : out std_logic_vector(63 downto 0);
    o_srfsh           : out std_logic_vector(63 downto 0);
    o_synch1          : out std_logic_vector(63 downto 0);
    o_synch2          : out std_logic_vector(63 downto 0);
    o_syncv           : out std_logic_vector(63 downto 0);
    o_extbuf          : out std_logic_vector(63 downto 0);
    o_extdata         : out std_logic_vector(63 downto 0);
    o_extwrite        : out std_logic_vector(63 downto 0);
    o_bgcolor         : out std_logic_vector(63 downto 0);
    o_busdir          : out std_logic_vector(63 downto 0);
    o_siglblid        : out std_logic_vector(63 downto 0);
    -- AXI4 master 1: GIF ring (read only)
    m_gif_axi_araddr  : out std_logic_vector(31 downto 0);
    m_gif_axi_arlen   : out std_logic_vector(7 downto 0);
    m_gif_axi_arsize  : out std_logic_vector(2 downto 0);
    m_gif_axi_arburst : out std_logic_vector(1 downto 0);
    m_gif_axi_arlock  : out std_logic;
    m_gif_axi_arcache : out std_logic_vector(3 downto 0);
    m_gif_axi_arprot  : out std_logic_vector(2 downto 0);
    m_gif_axi_arqos   : out std_logic_vector(3 downto 0);
    m_gif_axi_arvalid : out std_logic;
    m_gif_axi_arready : in  std_logic;
    m_gif_axi_rdata   : in  std_logic_vector(127 downto 0);
    m_gif_axi_rresp   : in  std_logic_vector(1 downto 0);
    m_gif_axi_rlast   : in  std_logic;
    m_gif_axi_rvalid  : in  std_logic;
    m_gif_axi_rready  : out std_logic;
    -- AXI4 master 2: GS memory (read and write)
    m_mem_axi_araddr  : out std_logic_vector(31 downto 0);
    m_mem_axi_arlen   : out std_logic_vector(7 downto 0);
    m_mem_axi_arsize  : out std_logic_vector(2 downto 0);
    m_mem_axi_arburst : out std_logic_vector(1 downto 0);
    m_mem_axi_arlock  : out std_logic;
    m_mem_axi_arcache : out std_logic_vector(3 downto 0);
    m_mem_axi_arprot  : out std_logic_vector(2 downto 0);
    m_mem_axi_arqos   : out std_logic_vector(3 downto 0);
    m_mem_axi_arvalid : out std_logic;
    m_mem_axi_arready : in  std_logic;
    m_mem_axi_rdata   : in  std_logic_vector(127 downto 0);
    m_mem_axi_rresp   : in  std_logic_vector(1 downto 0);
    m_mem_axi_rlast   : in  std_logic;
    m_mem_axi_rvalid  : in  std_logic;
    m_mem_axi_rready  : out std_logic;
    m_mem_axi_awaddr  : out std_logic_vector(31 downto 0);
    m_mem_axi_awlen   : out std_logic_vector(7 downto 0);
    m_mem_axi_awsize  : out std_logic_vector(2 downto 0);
    m_mem_axi_awburst : out std_logic_vector(1 downto 0);
    m_mem_axi_awlock  : out std_logic;
    m_mem_axi_awcache : out std_logic_vector(3 downto 0);
    m_mem_axi_awprot  : out std_logic_vector(2 downto 0);
    m_mem_axi_awqos   : out std_logic_vector(3 downto 0);
    m_mem_axi_awvalid : out std_logic;
    m_mem_axi_awready : in  std_logic;
    m_mem_axi_wdata   : out std_logic_vector(127 downto 0);
    m_mem_axi_wstrb   : out std_logic_vector(15 downto 0);
    m_mem_axi_wlast   : out std_logic;
    m_mem_axi_wvalid  : out std_logic;
    m_mem_axi_wready  : in  std_logic;
    m_mem_axi_bresp   : in  std_logic_vector(1 downto 0);
    m_mem_axi_bvalid  : in  std_logic;
    m_mem_axi_bready  : out std_logic;
    -- AXI4 master 3: frame buffer (write only)
    m_fb_axi_awaddr   : out std_logic_vector(31 downto 0);
    m_fb_axi_awlen    : out std_logic_vector(7 downto 0);
    m_fb_axi_awsize   : out std_logic_vector(2 downto 0);
    m_fb_axi_awburst  : out std_logic_vector(1 downto 0);
    m_fb_axi_awlock   : out std_logic;
    m_fb_axi_awcache  : out std_logic_vector(3 downto 0);
    m_fb_axi_awprot   : out std_logic_vector(2 downto 0);
    m_fb_axi_awqos    : out std_logic_vector(3 downto 0);
    m_fb_axi_awvalid  : out std_logic;
    m_fb_axi_awready  : in  std_logic;
    m_fb_axi_wdata    : out std_logic_vector(127 downto 0);
    m_fb_axi_wstrb    : out std_logic_vector(15 downto 0);
    m_fb_axi_wlast    : out std_logic;
    m_fb_axi_wvalid   : out std_logic;
    m_fb_axi_wready   : in  std_logic;
    m_fb_axi_bresp    : in  std_logic_vector(1 downto 0);
    m_fb_axi_bvalid   : in  std_logic;
    m_fb_axi_bready   : out std_logic;
    -- AXI4 master 4: overflow ring of the PATH1 FIFO (VU_P1_DDR, read and write)
    m_p1_axi_araddr   : out std_logic_vector(31 downto 0);
    m_p1_axi_arlen    : out std_logic_vector(7 downto 0);
    m_p1_axi_arsize   : out std_logic_vector(2 downto 0);
    m_p1_axi_arburst  : out std_logic_vector(1 downto 0);
    m_p1_axi_arlock   : out std_logic;
    m_p1_axi_arcache  : out std_logic_vector(3 downto 0);
    m_p1_axi_arprot   : out std_logic_vector(2 downto 0);
    m_p1_axi_arqos    : out std_logic_vector(3 downto 0);
    m_p1_axi_arvalid  : out std_logic;
    m_p1_axi_arready  : in  std_logic := '0';
    m_p1_axi_rdata    : in  std_logic_vector(127 downto 0) := (others => '0');
    m_p1_axi_rresp    : in  std_logic_vector(1 downto 0) := "00";
    m_p1_axi_rlast    : in  std_logic := '0';
    m_p1_axi_rvalid   : in  std_logic := '0';
    m_p1_axi_rready   : out std_logic;
    m_p1_axi_awaddr   : out std_logic_vector(31 downto 0);
    m_p1_axi_awlen    : out std_logic_vector(7 downto 0);
    m_p1_axi_awsize   : out std_logic_vector(2 downto 0);
    m_p1_axi_awburst  : out std_logic_vector(1 downto 0);
    m_p1_axi_awlock   : out std_logic;
    m_p1_axi_awcache  : out std_logic_vector(3 downto 0);
    m_p1_axi_awprot   : out std_logic_vector(2 downto 0);
    m_p1_axi_awqos    : out std_logic_vector(3 downto 0);
    m_p1_axi_awvalid  : out std_logic;
    m_p1_axi_awready  : in  std_logic := '0';
    m_p1_axi_wdata    : out std_logic_vector(127 downto 0);
    m_p1_axi_wstrb    : out std_logic_vector(15 downto 0);
    m_p1_axi_wlast    : out std_logic;
    m_p1_axi_wvalid   : out std_logic;
    m_p1_axi_wready   : in  std_logic := '0';
    m_p1_axi_bresp    : in  std_logic_vector(1 downto 0) := "00";
    m_p1_axi_bvalid   : in  std_logic := '0';
    m_p1_axi_bready   : out std_logic
  );
end entity gs_top;

architecture rtl of gs_top is

  function to_sl(b : boolean) return std_logic is
  begin
    if b then return '1'; else return '0'; end if;
  end function;

  constant IDLE_SETTLE : natural := 4;                   -- clocks before the GIF idle value becomes '1'
  constant N_CL        : natural := 4;                   -- clients of gs_memarb

  -- gs_regs outputs
  signal r_gif_enable  : std_logic;
  signal r_gif_base    : std_logic_vector(31 downto 0);
  signal r_gif_size    : std_logic_vector(31 downto 0);
  signal r_gif_wr_ptr  : std_logic_vector(31 downto 0);
  signal r_fb_base0    : std_logic_vector(31 downto 0);
  signal r_fb_base1    : std_logic_vector(31 downto 0);
  signal r_mem_flush   : std_logic;
  signal r_mem_clear   : std_logic;                      -- MEM_CTRL bit CLEAR (pulse)
  signal r_gif_unp_rst : std_logic;                      -- GIF_CTRL bit UNPACK_RESET (pulse)
  signal r_disp_start  : std_logic;
  signal r_disp_tv     : std_logic;
  signal r_disp_pal    : std_logic;
  signal r_disp_ext_vsync : std_logic;                   -- DISP_CTRL bit 4: vsync source of gs_vtimer
  signal r_pmode       : std_logic_vector(63 downto 0);
  signal r_smode2      : std_logic_vector(63 downto 0);
  signal r_dispfb1     : std_logic_vector(63 downto 0);
  signal r_display1    : std_logic_vector(63 downto 0);
  signal r_dispfb2     : std_logic_vector(63 downto 0);
  signal r_display2    : std_logic_vector(63 downto 0);

  -- gs_gifdma
  signal gif_rd_ptr    : std_logic_vector(31 downto 0);
  signal gif_dma_idle  : std_logic;
  signal gif_error     : std_logic;
  signal gif_ring_empty : std_logic;
  signal gif_cond      : std_logic;
  signal gif_idle      : std_logic;
  signal idle_cnt      : natural range 0 to IDLE_SETTLE := 0;

  -- gs_memarb: client vectors
  signal a_valid, a_ready, a_we, a_rvalid : std_logic_vector(N_CL - 1 downto 0);
  signal a_addr    : std_logic_vector(20 * N_CL - 1 downto 0);
  signal a_wdata   : std_logic_vector(32 * N_CL - 1 downto 0);
  signal a_be      : std_logic_vector(4 * N_CL - 1 downto 0);
  signal a_nmask   : std_logic_vector(8 * N_CL - 1 downto 0);
  signal a_rdata   : std_logic_vector(31 downto 0);
  signal a_fdone, a_fbusy, a_err : std_logic;

  -- gs_memarb <-> gs_mem
  signal m_valid, m_ready, m_we, m_rvalid, m_flush, m_fdone, m_axi_err : std_logic;
  -- second read lane of the core (gs_pcache only, ready and data stay '0' with gs_mem)
  signal cl_w1_ready   : std_logic := '0';              -- write lane of gs_pcache ('0' with gs_mem)
  signal cl_w1_go      : std_logic;
  -- second write lane of gs_pcache (DUAL_WR): the Z words of the core
  signal cl_w2_ready   : std_logic := '0';
  signal cl_w2_go      : std_logic;
  signal cl_w2_req     : std_logic;
  signal cl_w2_addr    : std_logic_vector(19 downto 0);
  signal cl_w2_data    : std_logic_vector(31 downto 0);
  signal cl_w2_be      : std_logic_vector(3 downto 0);
  signal cl_w2_nmask   : std_logic_vector(7 downto 0);
  signal cl_wr_z       : std_logic := '0';              -- the word of the core write port is a Z word
  signal cl_wr_lane    : std_logic;                     -- a lane takes the word of the core write port
  signal cl_w1_addr    : std_logic_vector(19 downto 0);
  signal w1_page       : std_logic_vector(8 downto 0) := (others => '0');   -- page of the last frame word
  signal w2_page       : std_logic_vector(8 downto 0) := (others => '0');   -- page of the last Z word
  signal cl_w2_cnt     : unsigned(31 downto 0) := (others => '0');          -- handshakes of the second core write port
  signal cl_wr2_valid  : std_logic := '0';              -- second write port of the core
  signal cl_wr2_go     : std_logic;
  signal cl_wr2_addr   : std_logic_vector(19 downto 0) := (others => '0');
  signal cl_wr2_data   : std_logic_vector(31 downto 0) := (others => '0');
  signal cl_wr2_be     : std_logic_vector(3 downto 0) := (others => '0');
  signal cl_wr2_nmask  : std_logic_vector(7 downto 0) := (others => '0');
  signal cl_rd2_valid  : std_logic := '0';
  signal cl_rd2_addr   : std_logic_vector(19 downto 0) := (others => '0');
  signal cl_rd2_ready  : std_logic := '0';
  signal cl_rd2_rvalid : std_logic := '0';
  signal cl_rd2_rdata  : std_logic_vector(31 downto 0) := (others => '0');
  signal m_addr    : std_logic_vector(19 downto 0);
  signal m_wdata, m_rdata : std_logic_vector(31 downto 0);
  signal m_be      : std_logic_vector(3 downto 0);
  signal m_nmask   : std_logic_vector(7 downto 0);

  -- gs_pcrtc and gs_fbout
  signal pc_valid  : std_logic;
  signal pc_addr   : std_logic_vector(19 downto 0);
  signal pc_busy   : std_logic;
  signal pc_width, pc_height : std_logic_vector(11 downto 0);
  signal px_valid, px_sof, px_eol, px_eof : std_logic;
  signal px_r, px_g, px_b : std_logic_vector(7 downto 0);
  signal fb_busy, fb_front, fb_done, fb_drop, fb_ready : std_logic;
  signal fb_fcnt, fb_dcnt : std_logic_vector(15 downto 0);

  -- video events: from gs_vtimer or from the ports
  signal ev_vsync, ev_hsint, ev_field : std_logic;

  signal vsync_cnt : unsigned(31 downto 0) := (others => '0');
  signal vsync_cnt_v : std_logic_vector(31 downto 0);
  signal mem_err, mem_err_clr, disp_busy : std_logic;

  -- GIF stream, GS reset and the events of the core (the source depends on CORE_EN)
  signal gif_valid_s, gif_ready_s : std_logic;
  signal gif_data_s    : std_logic_vector(127 downto 0);
  signal gs_reset_s    : std_logic;
  signal core_idle_s   : std_logic;                      -- idle value for the GIF idle rule
  signal core_idle_raw : std_logic;                      -- o_idle of gs_core (CORE_STATUS)
  -- vu1_port (firmware/recomp/hdl/vu) as a component: a design without VU1_EN does not need the VU sources
  component vu1_port is
    generic (PF_LOG2 : positive := 11; PF_REG : boolean := false; P1_DDR : boolean := false;
             P1_BASE : std_logic_vector(31 downto 0) := x"71000000"; P1_LOG2_BLK : positive := 16;
             DOVL : boolean := false; DUAL : boolean := false; VFAST : natural range 0 to 255 := 0;
             PB_LOG2 : natural := 0);
    port (
      clk, rst    : in  std_logic;
      vclk        : in  std_logic;
      i_tag_reset : in  std_logic;
      i_valid     : in  std_logic;
      o_ready     : out std_logic;
      i_data      : in  std_logic_vector(127 downto 0);
      o_valid     : out std_logic;
      i_ready     : in  std_logic;
      o_data      : out std_logic_vector(127 downto 0);
      o_path      : out std_logic_vector(1 downto 0);
      o_busy      : out std_logic;
      o_runs, o_pairs, o_unsup : out std_logic_vector(31 downto 0);
      o_act, o_xstall : out std_logic;
      o_run, o_starve : out std_logic;
      o_spill, o_p1_err : out std_logic;
      o_p1_awaddr  : out std_logic_vector(31 downto 0);
      o_p1_awlen   : out std_logic_vector(7 downto 0);
      o_p1_awvalid : out std_logic;
      i_p1_awready : in  std_logic;
      o_p1_wdata   : out std_logic_vector(127 downto 0);
      o_p1_wlast   : out std_logic;
      o_p1_wvalid  : out std_logic;
      i_p1_wready  : in  std_logic;
      i_p1_bresp   : in  std_logic_vector(1 downto 0);
      i_p1_bvalid  : in  std_logic;
      o_p1_araddr  : out std_logic_vector(31 downto 0);
      o_p1_arlen   : out std_logic_vector(7 downto 0);
      o_p1_arvalid : out std_logic;
      i_p1_arready : in  std_logic;
      i_p1_rdata   : in  std_logic_vector(127 downto 0);
      i_p1_rresp   : in  std_logic_vector(1 downto 0);
      i_p1_rlast   : in  std_logic;
      i_p1_rvalid  : in  std_logic);
  end component vu1_port;
  -- GIF stream behind vu1_port (or the ring stream without it)
  signal vp_valid, vp_ready, vp_busy : std_logic;
  signal vp_data       : std_logic_vector(127 downto 0);
  signal vp_path       : std_logic_vector(1 downto 0);
  signal vu_runs, vu_pairs, vu_unsup : std_logic_vector(31 downto 0);
  signal vu_act, vu_xstall, vu_run, vu_starve, vu_spill, vu_p1_err : std_logic;
  signal vu_c_act, vu_c_both, vu_c_xst, vu_c_run, vu_c_stv : unsigned(31 downto 0) := (others => '0');
  signal vu_c_spl : unsigned(30 downto 0) := (others => '0');
  signal vu_unsup_r    : std_logic_vector(31 downto 0);  -- VU1_UNSUP: bit 31 = VU1 is in the design
  signal core_flags_s  : std_logic_vector(15 downto 0);  -- o_flags of gs_core (CORE_STATUS)
  signal core_perf     : unsigned(31 downto 0);          -- o_perf of gs_core (PERF_CORE)
  signal r_perf_sel    : std_logic_vector(3 downto 0);   -- counter number of gs_regs (i_perf_sel of gs_core)
  signal mc_access, mc_miss, mc_wb, mc_fill : std_logic_vector(31 downto 0);  -- counters of gs_mem
  signal ev_signal, ev_finish : std_logic;
  signal ev_sig_we     : std_logic_vector(1 downto 0);
  signal ev_sig_data, ev_sig_mask : std_logic_vector(31 downto 0);

  -- ports of the core: client 1 (write) and client 2 (read) of gs_memarb
  signal cl_wr_valid, cl_rd_valid : std_logic;
  signal cl_wr_addr, cl_rd_addr : std_logic_vector(19 downto 0);
  signal cl_wr_data    : std_logic_vector(31 downto 0);
  signal cl_wr_be      : std_logic_vector(3 downto 0);
  signal cl_wr_nmask   : std_logic_vector(7 downto 0);

  -- memory clear engine (client 3 of gs_memarb while it is busy)
  signal clr_busy      : std_logic := '0';
  signal clr_done      : std_logic := '0';
  signal clr_addr      : unsigned(19 downto 0) := (others => '0');
  signal h_valid, h_we : std_logic;                      -- client 3: host port or clear engine
  signal tc_inval      : std_logic;                      -- write handshake of client 3 (texture cache of gs_core)
  signal h_addr        : std_logic_vector(19 downto 0);
  signal h_wdata       : std_logic_vector(31 downto 0);
  signal h_be          : std_logic_vector(3 downto 0);
  signal h_nmask       : std_logic_vector(7 downto 0);

  -- quad port of gs_core -> gs_quad_path (MEM_QUAD)
  signal q_valid, q_ready, q_abe, q_pabe, q_fba, q_colclamp : std_logic := '0';
  signal q_idle        : std_logic := '1';
  signal q_hold        : std_logic := '0';
  signal q_x, q_y      : std_logic_vector(10 downto 0) := (others => '0');
  signal q_mask        : std_logic_vector(3 downto 0) := (others => '0');
  signal q_rgba, q_z   : std_logic_vector(127 downto 0) := (others => '0');
  -- quad port at gs_core (before the register slice u_qslice)
  signal qc_valid, qc_ready : std_logic := '0';
  signal qc_idle       : std_logic := '1';
  signal qc_x, qc_y    : std_logic_vector(10 downto 0) := (others => '0');
  signal qc_mask       : std_logic_vector(3 downto 0) := (others => '0');
  signal qc_rgba, qc_z : std_logic_vector(127 downto 0) := (others => '0');
  signal q_frame, q_zbuf, q_test, q_alpha : std_logic_vector(63 downto 0) := (others => '0');
  signal q_cnt_access  : unsigned(31 downto 0) := (others => '0');
  signal t_valid, t_ready, t_rsp : std_logic := '0';
  signal t_addr        : std_logic_vector(19 downto 0) := (others => '0');
  signal t_data        : std_logic_vector(31 downto 0) := (others => '0');
  signal t_line        : std_logic_vector(511 downto 0) := (others => '0');
  -- line port of the texture cache of gs_core (line lane of gs_pcache)
  constant TEX_LINE_ON : boolean := TEX_LINE and MEM_ONCHIP and not MEM_QUAD;
  constant DUAL_WR_ON  : boolean := DUAL_WR and MEM_ONCHIP and not MEM_QUAD and not TEX_HUM;
  constant TILE_ON     : boolean := TILE and MEM_ONCHIP and not MEM_QUAD and not TEX_HUM and PC_NB = 4;
  constant TRI_FIXED_ON : boolean := TRI_FIXED and not MEM_QUAD;
  constant TTILE_ON    : boolean := TTILE and TILE_ON and TRI_FIXED_ON and TEX_LINE_ON and LIN_FIXED and LIN_DIRECT and
                                    LIN_SHORT and LIN_FASTSUB;
  constant SPR_FIXED_ON : boolean := SPR_FIXED and TTILE_ON;
  constant TT_NOTEX_ON  : boolean := TT_NOTEX and TTILE_ON;
  constant TT_NEAR_ON   : boolean := TT_NEAR and TTILE_ON;
  -- tile port of the core (tile lane of gs_pcache)
  signal ti_quiet, pc_quiet : std_logic := '0';
  signal tir_valid, tir_sel, tir_ready, tir_miss, tir_rvalid : std_logic := '0';
  signal tir_sel2     : std_logic := '0';
  signal tir_addr2    : std_logic_vector(16 downto 0) := (others => '0');
  signal tir_addr  : std_logic_vector(16 downto 0) := (others => '0');
  signal tir_rdata : std_logic_vector(255 downto 0) := (others => '0');
  signal tiw_valid, tiw_sel, tiw_ready, tiw_miss : std_logic := '0';
  signal tiw_addr  : std_logic_vector(16 downto 0) := (others => '0');
  signal tiw_data  : std_logic_vector(255 downto 0) := (others => '0');
  signal tiw_be    : std_logic_vector(31 downto 0) := (others => '0');
  signal tl_valid, tl_ready, tl_rsp, tl_miss : std_logic := '0';
  signal tl_addr       : std_logic_vector(19 downto 0) := (others => '0');
  signal tl_data       : std_logic_vector(511 downto 0) := (others => '0');

begin

  ---------------------------------------------------------------------------
  -- video events: the timer gs_vtimer or the input ports
  ---------------------------------------------------------------------------
  g_vt : if VT_ENABLE generate
    u_vt : entity work.gs_vtimer
      generic map (CLK_HZ => VT_CLK_HZ)
      port map (
        clk => clk, rst => rst,
        i_ext_sel => r_disp_ext_vsync, i_ext_vsync => i_ext_vsync,
        i_pal => r_disp_pal, i_interlace => r_smode2(0),
        o_vsync => ev_vsync, o_hsync => ev_hsint, o_field => ev_field,
        o_frame_cnt => open
      );
  end generate g_vt;

  g_no_vt : if not VT_ENABLE generate
    ev_vsync <= i_vsync;
    ev_hsint <= i_hsint;
    ev_field <= i_field;
  end generate g_no_vt;

  ---------------------------------------------------------------------------
  -- register block
  ---------------------------------------------------------------------------
  u_regs : entity work.gs_regs
    generic map (C_ADDR_W => 12, C_PTR_W => 32)
    port map (
      clk => clk, rst => rst,
      s_axi_awaddr => s_axi_awaddr, s_axi_awvalid => s_axi_awvalid, s_axi_awready => s_axi_awready,
      s_axi_wdata => s_axi_wdata, s_axi_wstrb => s_axi_wstrb, s_axi_wvalid => s_axi_wvalid,
      s_axi_wready => s_axi_wready, s_axi_bresp => s_axi_bresp, s_axi_bvalid => s_axi_bvalid,
      s_axi_bready => s_axi_bready, s_axi_araddr => s_axi_araddr, s_axi_arvalid => s_axi_arvalid,
      s_axi_arready => s_axi_arready, s_axi_rdata => s_axi_rdata, s_axi_rresp => s_axi_rresp,
      s_axi_rvalid => s_axi_rvalid, s_axi_rready => s_axi_rready,
      o_gif_enable => r_gif_enable, o_gif_unpack_reset => r_gif_unp_rst,
      o_gif_base => r_gif_base, o_gif_size => r_gif_size,
      o_gif_wr_ptr => r_gif_wr_ptr, i_gif_rd_ptr => gif_rd_ptr, i_gif_idle => gif_idle,
      i_gif_error => gif_error,
      i_core_flags => core_flags_s, i_core_idle => core_idle_raw, i_core_present => to_sl(CORE_EN),
      o_perf_sel => r_perf_sel, i_perf => core_perf,
      i_cnt_access => mc_access, i_cnt_miss => mc_miss, i_cnt_wb => mc_wb, i_cnt_fill => mc_fill,
      i_vu_runs => vu_runs, i_vu_pairs => vu_pairs, i_vu_unsup => vu_unsup_r,
      i_vu_act => std_logic_vector(vu_c_act), i_vu_both => std_logic_vector(vu_c_both), i_vu_xstall => std_logic_vector(vu_c_xst),
      i_vu_run => std_logic_vector(vu_c_run), i_vu_starve => std_logic_vector(vu_c_stv),
      i_vu_spill => vu_p1_err & std_logic_vector(vu_c_spl),
      o_fb_base0 => r_fb_base0, o_fb_base1 => r_fb_base1, i_fb_busy => fb_busy,
      i_fb_front => fb_front, i_fb_frame_cnt => fb_fcnt, i_fb_drop_cnt => fb_dcnt,
      i_fb_frame_done => fb_done, i_fb_frame_drop => fb_drop,
      o_mem_flush => r_mem_flush, i_mem_flush_done => a_fdone, i_mem_flush_busy => a_fbusy,
      i_mem_err => mem_err, o_mem_err_clr => mem_err_clr,
      o_mem_clear => r_mem_clear, i_mem_clear_busy => clr_busy, i_mem_clear_done => clr_done,
      o_disp_start => r_disp_start, o_disp_tv => r_disp_tv, o_disp_pal => r_disp_pal,
      o_disp_ext_vsync => r_disp_ext_vsync,
      i_disp_busy => disp_busy, i_vsync => ev_vsync, i_vsync_cnt => vsync_cnt_v,
      i_ev_signal => ev_signal, i_ev_finish => ev_finish, i_ev_hsint => ev_hsint,
      i_ev_vsint => ev_vsync, i_ev_edwint => i_edwint, i_field => ev_field,
      i_sig_we => ev_sig_we, i_sig_data => ev_sig_data, i_sig_mask => ev_sig_mask,
      o_gs_reset => gs_reset_s,
      o_pmode => r_pmode, o_smode1 => o_smode1, o_smode2 => r_smode2, o_srfsh => o_srfsh,
      o_synch1 => o_synch1, o_synch2 => o_synch2, o_syncv => o_syncv,
      o_dispfb1 => r_dispfb1, o_display1 => r_display1, o_dispfb2 => r_dispfb2,
      o_display2 => r_display2, o_extbuf => o_extbuf, o_extdata => o_extdata,
      o_extwrite => o_extwrite, o_bgcolor => o_bgcolor, o_csr => open, o_imr => open,
      o_busdir => o_busdir, o_siglblid => o_siglblid,
      o_irq => o_irq
    );

  o_gs_reset  <= gs_reset_s;
  o_gif_unpack_reset <= r_gif_unp_rst;
  mem_err     <= a_err or m_axi_err;
  disp_busy   <= pc_busy or fb_busy;
  vsync_cnt_v <= std_logic_vector(vsync_cnt);

  -- vsync counter (register VSYNC_COUNT)
  p_vsync : process (clk)
  begin
    if rising_edge(clk) then
      if rst = '1' then
        vsync_cnt <= (others => '0');
      elsif ev_vsync = '1' then
        vsync_cnt <= vsync_cnt + 1;
      end if;
    end if;
  end process p_vsync;

  ---------------------------------------------------------------------------
  -- GIF ring reader
  ---------------------------------------------------------------------------
  u_gif : entity work.gs_gifdma
    generic map (ADDR_W => 32, BURST_LEN => GIF_BURST, FIFO_DEPTH => GIF_FIFO)
    port map (
      clk => clk, i_reset => rst,
      i_enable => r_gif_enable, i_base => r_gif_base, i_size => r_gif_size, i_wr_ptr => r_gif_wr_ptr,
      o_rd_ptr => gif_rd_ptr, o_idle => gif_dma_idle, o_error => gif_error,
      o_axi_araddr => m_gif_axi_araddr, o_axi_arlen => m_gif_axi_arlen, o_axi_arsize => m_gif_axi_arsize,
      o_axi_arburst => m_gif_axi_arburst, o_axi_arvalid => m_gif_axi_arvalid, i_axi_arready => m_gif_axi_arready,
      i_axi_rdata => m_gif_axi_rdata, i_axi_rresp => m_gif_axi_rresp, i_axi_rlast => m_gif_axi_rlast,
      i_axi_rvalid => m_gif_axi_rvalid, o_axi_rready => m_gif_axi_rready,
      o_valid => gif_valid_s, i_ready => gif_ready_s, o_data => gif_data_s
    );

  o_gif_valid <= gif_valid_s;
  o_gif_data  <= gif_data_s;

  -- GIF idle value: stopped, or ring empty and core idle for IDLE_SETTLE clocks
  gif_ring_empty <= '1' when gif_rd_ptr = r_gif_wr_ptr else '0';
  gif_cond       <= gif_dma_idle or (gif_ring_empty and core_idle_s);

  p_idle : process (clk)
  begin
    if rising_edge(clk) then
      if rst = '1' then
        idle_cnt <= 0;
      elsif gif_cond = '1' then
        if idle_cnt < IDLE_SETTLE then
          idle_cnt <= idle_cnt + 1;
        end if;
      else
        idle_cnt <= 0;
      end if;
    end if;
  end process p_idle;

  gif_idle <= '1' when idle_cnt = IDLE_SETTLE and (gif_dma_idle = '1' or gif_ring_empty = '1') else '0';

  ---------------------------------------------------------------------------
  -- GS memory: clients, arbiter and cache (gs_mem) or memory on chip (gs_pcache)
  ---------------------------------------------------------------------------
  -- client 0: display read, 1: core write, 2: core read, 3: host (the clear engine while it is busy)
  -- a core write goes on the write lane of gs_pcache if the lane is free, else through the arbiter
  -- DUAL_WR: the write lane takes the frame words (and the IMAGE words), the second write lane takes the Z
  -- words. Thus the page register of each lane stays on its buffer. A Z word comes from the second write port of
  -- the core (together with its frame word, which goes to the write lane or to the arbiter), or from the write
  -- port (cl_wr_z). The two words of the core are different words (gs_core), thus their order has no effect. Without DUAL_WR cl_wr_z and cl_wr2_valid are '0'.
  cl_w1_go   <= cl_wr_valid and not cl_wr_z and cl_w1_ready;
  cl_wr2_go  <= cl_wr2_valid and (a_ready(1) or cl_w1_go) and cl_w2_ready;
  cl_w2_go   <= cl_wr2_go or (cl_wr_valid and cl_wr_z and cl_w2_ready);
  cl_w2_req  <= cl_wr2_valid or (cl_wr_valid and cl_wr_z);
  -- A lane is ready only for the page of its address in the clock before. Thus each lane gets the page of its
  -- last word while the write port has a word of the other kind (w1_page, w2_page).
  cl_w1_addr  <= cl_wr_addr when cl_wr_z = '0' or not DUAL_WR_ON else w1_page & "00000000000";
  cl_w2_addr  <= cl_wr2_addr when cl_wr2_valid = '1' else
                 cl_wr_addr when cl_wr_z = '1' else w2_page & "00000000000";
  p_wpage : process (clk)
  begin
    if rising_edge(clk) then
      if cl_wr_valid = '1' and cl_wr_z = '0' then
        w1_page <= cl_wr_addr(19 downto 11);
      end if;
      if cl_wr2_valid = '1' then
        w2_page <= cl_wr2_addr(19 downto 11);
      elsif cl_wr_valid = '1' and cl_wr_z = '1' then
        w2_page <= cl_wr_addr(19 downto 11);
      end if;
      if cl_wr2_go = '1' then
        cl_w2_cnt <= cl_w2_cnt + 1;
      end if;
    end if;
  end process;
  cl_w2_data  <= cl_wr2_data when cl_wr2_valid = '1' else cl_wr_data;
  cl_w2_be    <= cl_wr2_be when cl_wr2_valid = '1' else cl_wr_be;
  cl_w2_nmask <= cl_wr2_nmask when cl_wr2_valid = '1' else cl_wr_nmask;
  cl_wr_lane <= cl_w1_go or (cl_wr_valid and cl_wr_z and cl_w2_ready);
  a_valid <= h_valid & cl_rd_valid & (cl_wr_valid and not cl_wr_lane) & pc_valid;
  a_we    <= h_we & '0' & '1' & '0';
  a_addr  <= h_addr & cl_rd_addr & cl_wr_addr & pc_addr;
  a_wdata <= h_wdata & x"00000000" & cl_wr_data & x"00000000";
  a_be    <= h_be & "1111" & cl_wr_be & "1111";
  a_nmask <= h_nmask & x"FF" & cl_wr_nmask & x"FF";

  -- tile port of gs_core: no write is in gs_pcache and the stage register of the arbiter holds no write
  ti_quiet <= pc_quiet and not (m_valid and m_we);

  -- texture cache of gs_core (gs_texc): each write of client 3 (host port or clear engine) makes all lines invalid
  tc_inval <= h_valid and h_we and a_ready(3);
  -- client 3: the clear engine writes full words of zero while it is busy, else the host port
  h_valid <= '1'                           when clr_busy = '1' else i_host_valid;
  h_we    <= '1'                           when clr_busy = '1' else i_host_we;
  h_addr  <= std_logic_vector(clr_addr)    when clr_busy = '1' else i_host_addr;
  h_wdata <= (others => '0')               when clr_busy = '1' else i_host_wdata;
  h_be    <= "1111"                        when clr_busy = '1' else i_host_be;
  h_nmask <= x"FF"                         when clr_busy = '1' else i_host_nmask;

  -- memory clear engine: one write request for each word, the address moves at each handshake
  p_clr : process (clk)
  begin
    if rising_edge(clk) then
      clr_done <= '0';
      if rst = '1' then
        clr_busy <= '0';
        clr_addr <= (others => '0');
      elsif clr_busy = '0' then
        if r_mem_clear = '1' then
          clr_busy <= '1';
          clr_addr <= (others => '0');
        end if;
      elsif a_ready(3) = '1' then
        if clr_addr = to_unsigned(CLR_WORDS - 1, 20) then
          clr_busy <= '0';
          clr_done <= '1';
        end if;
        clr_addr <= clr_addr + 1;
      end if;
    end if;
  end process p_clr;

  o_core_wr_ready  <= a_ready(1) or cl_wr_lane;
  o_core_rd_ready  <= a_ready(2);
  o_host_ready     <= a_ready(3) and not clr_busy;
  o_core_rd_rvalid <= a_rvalid(2);
  o_host_rvalid    <= a_rvalid(3);
  o_mem_rdata      <= a_rdata;

  u_arb : entity work.gs_memarb
    generic map (N_CLIENTS => N_CL)
    port map (
      clk => clk, rst => rst,
      i_valid => a_valid, o_ready => a_ready, i_we => a_we, i_addr => a_addr,
      i_wdata => a_wdata, i_be => a_be, i_nmask => a_nmask,
      o_rvalid => a_rvalid, o_rdata => a_rdata,
      i_flush => r_mem_flush, o_flush_done => a_fdone, o_flush_busy => a_fbusy, o_err => a_err,
      i_err_clr => mem_err_clr,
      o_m_valid => m_valid, i_m_ready => m_ready, o_m_we => m_we, o_m_addr => m_addr,
      o_m_wdata => m_wdata, o_m_be => m_be, o_m_nmask => m_nmask,
      i_m_rvalid => m_rvalid, i_m_rdata => m_rdata,
      o_m_flush => m_flush, i_m_flush_done => m_fdone
    );

  g_mem_ddr : if not MEM_ONCHIP and not MEM_QUAD generate
  u_mem : entity work.gs_mem
    generic map (SET_BITS => SET_BITS, C_BASE => GS_MEM_BASE)
    port map (
      clk => clk, rst => rst,
      i_valid => m_valid, o_ready => m_ready, i_we => m_we, i_addr => m_addr,
      i_wdata => m_wdata, i_be => m_be, i_nmask => m_nmask,
      o_rvalid => m_rvalid, o_rdata => m_rdata,
      i_flush => m_flush, o_flush_done => m_fdone, o_idle => o_mem_idle, o_axi_err => m_axi_err,
      i_err_clr => mem_err_clr,
      o_cnt_access => mc_access, o_cnt_miss => mc_miss, o_cnt_wb => mc_wb, o_cnt_fill => mc_fill,
      o_axi_araddr => m_mem_axi_araddr, o_axi_arlen => m_mem_axi_arlen, o_axi_arsize => m_mem_axi_arsize,
      o_axi_arburst => m_mem_axi_arburst, o_axi_arvalid => m_mem_axi_arvalid, i_axi_arready => m_mem_axi_arready,
      i_axi_rdata => m_mem_axi_rdata, i_axi_rresp => m_mem_axi_rresp, i_axi_rlast => m_mem_axi_rlast,
      i_axi_rvalid => m_mem_axi_rvalid, o_axi_rready => m_mem_axi_rready,
      o_axi_awaddr => m_mem_axi_awaddr, o_axi_awlen => m_mem_axi_awlen, o_axi_awsize => m_mem_axi_awsize,
      o_axi_awburst => m_mem_axi_awburst, o_axi_awvalid => m_mem_axi_awvalid, i_axi_awready => m_mem_axi_awready,
      o_axi_wdata => m_mem_axi_wdata, o_axi_wstrb => m_mem_axi_wstrb, o_axi_wlast => m_mem_axi_wlast,
      o_axi_wvalid => m_mem_axi_wvalid, i_axi_wready => m_mem_axi_wready,
      i_axi_bresp => m_mem_axi_bresp, i_axi_bvalid => m_mem_axi_bvalid, o_axi_bready => m_mem_axi_bready
    );
  end generate g_mem_ddr;

  -- the memory on chip: the same ports as gs_mem (port map in another layout than u_mem)
  g_mem_chip : if MEM_ONCHIP and not MEM_QUAD generate
    u_pmem : entity work.gs_pcache
      generic map (NU => PC_NU, NBR => PC_NBR, NB => PC_NB, RD_PIPE => PC_RD_PIPE, C_BASE => GS_MEM_BASE,
                   LINE => TEX_LINE_ON, UCAS => PC_UCAS, TILE => TILE_ON)
      port map (clk => clk, rst => rst,
        i_tr_valid => tir_valid, i_tr_sel => tir_sel, i_tr_sel2 => tir_sel2, i_tr_addr => tir_addr, i_tr_addr2 => tir_addr2, o_tr_ready => tir_ready,
        o_tr_miss => tir_miss, o_tr_rvalid => tir_rvalid, o_tr_rdata => tir_rdata,
        i_tw_valid => tiw_valid, i_tw_sel => tiw_sel, i_tw_addr => tiw_addr, i_tw_data => tiw_data,
        i_tw_be => tiw_be, o_tw_ready => tiw_ready, o_tw_miss => tiw_miss, o_tl_quiet => pc_quiet,
        i_ln_valid => tl_valid, i_ln_addr => tl_addr, o_ln_ready => tl_ready, o_ln_rvalid => tl_rsp,
        o_ln_miss => tl_miss, o_ln_data => tl_data,
        i_valid => m_valid, o_ready => m_ready, i_we => m_we, i_addr => m_addr, i_wdata => m_wdata,
        i_be => m_be, i_nmask => m_nmask, o_rvalid => m_rvalid, o_rdata => m_rdata,
        i_l1_valid => cl_rd2_valid, i_l1_addr => cl_rd2_addr, o_l1_ready => cl_rd2_ready,
        o_l1_rvalid => cl_rd2_rvalid, o_l1_rdata => cl_rd2_rdata,
        i_w1_valid => cl_w1_go, i_w1_addr => cl_w1_addr, i_w1_wdata => cl_wr_data, i_w1_be => cl_wr_be,
        i_w1_nmask => cl_wr_nmask, o_w1_ready => cl_w1_ready,
        i_w2_req => cl_w2_req, i_w2_valid => cl_w2_go, i_w2_addr => cl_w2_addr, i_w2_wdata => cl_w2_data,
        i_w2_be => cl_w2_be, i_w2_nmask => cl_w2_nmask, o_w2_ready => cl_w2_ready,
        i_flush => m_flush, o_flush_done => m_fdone, o_idle => o_mem_idle,
        o_axi_err => m_axi_err, i_err_clr => mem_err_clr,
        o_cnt_access => mc_access, o_cnt_miss => mc_miss, o_cnt_wb => mc_wb, o_cnt_fill => mc_fill,
        o_axi_araddr => m_mem_axi_araddr, o_axi_arlen => m_mem_axi_arlen, o_axi_arsize => m_mem_axi_arsize,
        o_axi_arburst => m_mem_axi_arburst, o_axi_arvalid => m_mem_axi_arvalid,
        i_axi_arready => m_mem_axi_arready, i_axi_rdata => m_mem_axi_rdata, i_axi_rresp => m_mem_axi_rresp,
        i_axi_rlast => m_mem_axi_rlast, i_axi_rvalid => m_mem_axi_rvalid, o_axi_rready => m_mem_axi_rready,
        o_axi_awaddr => m_mem_axi_awaddr, o_axi_awlen => m_mem_axi_awlen, o_axi_awsize => m_mem_axi_awsize,
        o_axi_awburst => m_mem_axi_awburst, o_axi_awvalid => m_mem_axi_awvalid,
        i_axi_awready => m_mem_axi_awready, o_axi_wdata => m_mem_axi_wdata, o_axi_wstrb => m_mem_axi_wstrb,
        o_axi_wlast => m_mem_axi_wlast, o_axi_wvalid => m_mem_axi_wvalid, i_axi_wready => m_mem_axi_wready,
        i_axi_bresp => m_mem_axi_bresp, i_axi_bvalid => m_mem_axi_bvalid, o_axi_bready => m_mem_axi_bready);
  end generate g_mem_chip;

  -- Quad memory (MEM_QUAD): gs_quad_path holds the GS memory on chip (PAGED, the DDR region is the backing store).
  -- gs_memarb goes to the client port (the port of gs_pcache, one word in each clock). The quads of gs_core go to the
  -- quad input through the register slice u_qslice (q_idle of gs_core includes the slice), the texture lines of
  -- gs_tri_qtex (in gs_core) go to the texture port (TLINE). The second read lane and the write lane of gs_pcache are not used ('0'). q_hold: a write of gs_memarb
  -- is in its stage register (not yet at the client port), the core then does not start the next primitive.
  -- The unit has no AXI response check (o_axi_err '0'). MEM_ACCESS counts the requests of the client port, MEM_MISS
  -- the page misses of the quads, the client port and the texture port, MEM_WB the write-backs, MEM_FILL the
  -- prefetch loads.
  g_mem_quad : if MEM_QUAD generate
    signal cm, cc, ct, cp : std_logic_vector(31 downto 0);
    signal qs_empty : std_logic;
  begin
    -- register slice: the ready path of the quad unit (stage S, scoreboard) does not go into gs_core.
    -- The context registers (q_frame to q_alpha) do not change before i_q_idle, thus they go directly.
    u_qslice : entity work.gs_rslice
      generic map (W => 282)
      port map (clk => clk, rst => rst, i_valid => qc_valid, o_ready => qc_ready,
        i_data => qc_x & qc_y & qc_mask & qc_rgba & qc_z,
        o_valid => q_valid, i_ready => q_ready,
        o_data(281 downto 271) => q_x, o_data(270 downto 260) => q_y, o_data(259 downto 256) => q_mask,
        o_data(255 downto 128) => q_rgba, o_data(127 downto 0) => q_z, o_empty => qs_empty);
    qc_idle <= q_idle and qs_empty;
    u_qmem : entity work.gs_quad_path
      generic map (NB => PC_NB, ROTATE => true, FRAMES => PC_NU + PC_NBR, FRAMES_B => PC_NBR,
                   RD_PIPE => PC_RD_PIPE, SB => true, PAGED => true, TLINE => true, C_BASE => GS_MEM_BASE)
      port map (clk => clk, rst => rst,
        i_valid => q_valid, o_ready => q_ready, i_x => q_x, i_y => q_y, i_mask => q_mask, i_rgba => q_rgba,
        i_z => q_z,
        i_fbp => q_frame(8 downto 0) & "00000", i_zbp => q_zbuf(8 downto 0) & "00000", i_fbw => q_frame(21 downto 16),
        i_fpsm => q_frame(29 downto 24), i_zpsm => q_zbuf(27 downto 24), i_fbmsk => q_frame(63 downto 32),
        i_zte => q_test(16), i_ztst => q_test(18 downto 17), i_zmsk => q_zbuf(32), i_abe => q_abe,
        i_a_sel => q_alpha(1 downto 0), i_b_sel => q_alpha(3 downto 2), i_c_sel => q_alpha(5 downto 4),
        i_d_sel => q_alpha(7 downto 6), i_fix => q_alpha(39 downto 32), i_colclamp => q_colclamp,
        i_ate => q_test(0), i_atst => q_test(3 downto 1), i_aref => q_test(11 downto 4),
        i_afail => q_test(13 downto 12), i_date => q_test(14), i_datm => q_test(15), i_pabe => q_pabe,
        i_fba => q_fba,
        o_conf => open, o_idle => o_mem_idle, o_q_idle => q_idle,
        i_h_we => '0', i_h_re => '0', i_h_addr => (others => '0'), i_h_wd => (others => '0'),
        o_h_valid => open, o_h_rd => open,
        i_flush => m_flush, o_flush_done => m_fdone, o_cnt_miss => cm, o_cnt_wb => mc_wb, o_cnt_pf => cp,
        i_pf_valid => '0', i_pf_page => (others => '0'), o_pf_ready => open,
        i_t_valid => t_valid, i_t_addr => t_addr, o_t_ready => t_ready, o_t_rsp => t_rsp, o_t_data => t_data,
        o_t_line => t_line, o_cnt_tmiss => ct,
        i_c_valid => m_valid, o_c_ready => m_ready, i_c_we => m_we, i_c_addr => m_addr, i_c_wdata => m_wdata,
        i_c_be => m_be, i_c_nmask => m_nmask, o_c_rvalid => m_rvalid, o_c_rdata => m_rdata, o_cnt_cmiss => cc,
        o_axi_araddr => m_mem_axi_araddr, o_axi_arlen => m_mem_axi_arlen, o_axi_arsize => m_mem_axi_arsize,
        o_axi_arburst => m_mem_axi_arburst, o_axi_arvalid => m_mem_axi_arvalid,
        i_axi_arready => m_mem_axi_arready, i_axi_rdata => m_mem_axi_rdata,
        i_axi_rlast => m_mem_axi_rlast, i_axi_rvalid => m_mem_axi_rvalid, o_axi_rready => m_mem_axi_rready,
        o_axi_awaddr => m_mem_axi_awaddr, o_axi_awlen => m_mem_axi_awlen, o_axi_awsize => m_mem_axi_awsize,
        o_axi_awburst => m_mem_axi_awburst, o_axi_awvalid => m_mem_axi_awvalid,
        i_axi_awready => m_mem_axi_awready, o_axi_wdata => m_mem_axi_wdata, o_axi_wstrb => m_mem_axi_wstrb,
        o_axi_wlast => m_mem_axi_wlast, o_axi_wvalid => m_mem_axi_wvalid, i_axi_wready => m_mem_axi_wready,
        i_axi_bvalid => m_mem_axi_bvalid, o_axi_bready => m_mem_axi_bready);
    m_axi_err <= '0';
    q_hold    <= m_valid and m_we;
    mc_miss   <= std_logic_vector(unsigned(cm) + unsigned(cc) + unsigned(ct));
    mc_fill   <= cp;
    mc_access <= std_logic_vector(q_cnt_access);
    process (clk)
    begin
      if rising_edge(clk) then
        if m_valid = '1' and m_ready = '1' then q_cnt_access <= q_cnt_access + 1; end if;
        if rst = '1' then q_cnt_access <= (others => '0'); end if;
      end if;
    end process;
  end generate g_mem_quad;

  ---------------------------------------------------------------------------
  -- drawing core: gs_core and gs_events inside (CORE_EN = true), or the ports of the outside core
  ---------------------------------------------------------------------------
  g_core : if CORE_EN generate
    signal core_rst    : std_logic;                      -- reset of the core: rst or the GS reset pulse
    signal core_ready  : std_logic;
    signal core_valid  : std_logic;
    signal core_take   : std_logic;
    signal ev_hold, ev_pending : std_logic;
    signal gif_rst     : std_logic;                      -- GIF reset of the core: core_rst or the unpack reset pulse
  begin
    core_rst <= rst or gs_reset_s;
    gif_rst  <= core_rst or r_gif_unp_rst;

    -- GIF handshake: the stream waits if the event queue is nearly full (ev_hold). In the clock of the unpack
    -- reset the stream also waits: gif_unpack does not take a quadword in the clock of its reset.
    core_valid  <= vp_valid and not ev_hold and not r_gif_unp_rst;
    vp_ready    <= core_ready and not ev_hold and not r_gif_unp_rst;

    g_vu1 : if VU1_EN generate
      u_vu1 : vu1_port
        generic map (PF_LOG2 => VU_PF_LOG2, PF_REG => VU_PF_REG, P1_DDR => VU_P1_DDR, P1_BASE => VU_P1_BASE, P1_LOG2_BLK => VU_P1_LOG2_BLK,
                     DOVL => VU_DOVL, DUAL => VU_DUAL, VFAST => VU_FAST, PB_LOG2 => VU_PB_LOG2)
        port map (
          clk => clk, rst => rst, vclk => vclk, i_tag_reset => r_gif_unp_rst,
          i_valid => gif_valid_s, o_ready => gif_ready_s, i_data => gif_data_s,
          o_valid => vp_valid, i_ready => vp_ready, o_data => vp_data, o_path => vp_path, o_busy => vp_busy,
          o_runs => vu_runs, o_pairs => vu_pairs, o_unsup => vu_unsup, o_act => vu_act, o_xstall => vu_xstall,
          o_run => vu_run, o_starve => vu_starve, o_spill => vu_spill, o_p1_err => vu_p1_err,
          o_p1_awaddr => m_p1_axi_awaddr, o_p1_awlen => m_p1_axi_awlen, o_p1_awvalid => m_p1_axi_awvalid,
          i_p1_awready => m_p1_axi_awready, o_p1_wdata => m_p1_axi_wdata, o_p1_wlast => m_p1_axi_wlast,
          o_p1_wvalid => m_p1_axi_wvalid, i_p1_wready => m_p1_axi_wready, i_p1_bresp => m_p1_axi_bresp,
          i_p1_bvalid => m_p1_axi_bvalid, o_p1_araddr => m_p1_axi_araddr, o_p1_arlen => m_p1_axi_arlen,
          o_p1_arvalid => m_p1_axi_arvalid, i_p1_arready => m_p1_axi_arready, i_p1_rdata => m_p1_axi_rdata,
          i_p1_rresp => m_p1_axi_rresp, i_p1_rlast => m_p1_axi_rlast, i_p1_rvalid => m_p1_axi_rvalid);
    end generate g_vu1;
    g_no_vu1 : if not VU1_EN generate
      vp_valid <= gif_valid_s; gif_ready_s <= vp_ready; vp_data <= gif_data_s; vp_path <= "11"; vp_busy <= '0';
      vu_runs <= (others => '0'); vu_pairs <= (others => '0'); vu_unsup <= (others => '0');
      vu_act <= '0'; vu_xstall <= '0'; vu_run <= '0'; vu_starve <= '0'; vu_spill <= '0'; vu_p1_err <= '0';
      m_p1_axi_awaddr <= (others => '0'); m_p1_axi_awlen <= (others => '0'); m_p1_axi_awvalid <= '0';
      m_p1_axi_wdata <= (others => '0'); m_p1_axi_wlast <= '0'; m_p1_axi_wvalid <= '0';
      m_p1_axi_araddr <= (others => '0'); m_p1_axi_arlen <= (others => '0'); m_p1_axi_arvalid <= '0';
    end generate g_no_vu1;
    -- VU1_ACT, VU1_BOTH, VU1_XSTALL (gs_regs): clocks with VU1 in work, with VU1 and gs_core in work, with VU1 stopped by
    -- the full PATH1 FIFO
    p_vu_cnt : process (clk)
    begin
      if rising_edge(clk) then
        if vu_act = '1' then vu_c_act <= vu_c_act + 1; end if;
        if vu_act = '1' and core_idle_raw = '0' then vu_c_both <= vu_c_both + 1; end if;
        if vu_xstall = '1' then vu_c_xst <= vu_c_xst + 1; end if;
        if vu_run = '1' then vu_c_run <= vu_c_run + 1; end if;
        if vu_starve = '1' then vu_c_stv <= vu_c_stv + 1; end if;
        if vu_spill = '1' then vu_c_spl <= vu_c_spl + 1; end if;
        if rst = '1' then vu_c_act <= (others => '0'); vu_c_both <= (others => '0'); vu_c_xst <= (others => '0');
          vu_c_run <= (others => '0'); vu_c_stv <= (others => '0'); vu_c_spl <= (others => '0'); end if;
      end if;
    end process;
    vu_unsup_r <= '1' & vu_unsup(30 downto 0) when VU1_EN else (others => '0');
    core_take   <= core_valid and core_ready;

    u_core : entity work.gs_core
      generic map (TEX_COMPACT => TEX_COMPACT, LIN_FIXED => LIN_FIXED, LIN_DIRECT => LIN_DIRECT, LIN_FASTSUB => LIN_FASTSUB, LIN_SHORT => LIN_SHORT, PIX_SHORT => PIX_SHORT, SB_FAST => SB_FAST, FAST_FP => FAST_FP, TEX_HUM => TEX_HUM, QUAD => MEM_QUAD, QTEX => QTEX,
                   TRI_COV => TRI_COV, TEX_LINE => TEX_LINE_ON, PERF_CLASS => PERF_CLASS, DUAL_WR => DUAL_WR_ON,
                   TILE => TILE_ON, TRI_FIXED => TRI_FIXED_ON, TTILE => TTILE_ON, SPR_FIXED => SPR_FIXED_ON,
                   TT_NOTEX => TT_NOTEX_ON, TT_NEAR => TT_NEAR_ON, TT_LANES => TT_LANES,
                   CHAIN => TT_CHAIN and TTILE_ON, TT_PIPE => TT_PIPE and TT_CHAIN and TTILE_ON and TRI_FIXED_ON,
                   OVL_RECT => OVL_RECT, TEX_PREF => TEX_PREF, TEX_LOOK => TEX_LOOK, TT_SET_BITS => TT_SET_BITS,
                   TT_CT16 => TT_CT16, TT_PREF => TT_PREF, TT_LOOK => TT_LOOK, TT_SBUF => TT_SBUF,
                   XF_GROUP => XF_GROUP, TT_SBOX => TT_SBOX and TTILE_ON, TT_SUFAST => TT_SUFAST, TT_COV2 => TT_COV2, CH_PRIM => CH_PRIM and TT_CHAIN and TTILE_ON,
                   TCOPY => TCOPY and TILE_ON and TTILE_ON,
                   TT_ZPRE => TT_ZPRE and TT_PIPE and TT_CHAIN and TILE_ON and TTILE_ON and TRI_FIXED_ON,
                   TT_ZPART => TT_ZPART,
                   TILE_RQ  => TILE_RQ,
                   TT_SPAN => TT_SPAN and TTILE_ON and TRI_FIXED_ON,
                   XF_TILE => XF_TILE and TILE_ON, CH_FAST => CH_FAST)
      port map (
        i_ti_quiet => ti_quiet,
        o_tir_valid => tir_valid, o_tir_sel => tir_sel, o_tir_sel2 => tir_sel2, o_tir_addr => tir_addr, o_tir_addr2 => tir_addr2, i_tir_ready => tir_ready,
        i_tir_miss => tir_miss, i_tir_rvalid => tir_rvalid, i_tir_rdata => tir_rdata,
        o_tiw_valid => tiw_valid, o_tiw_sel => tiw_sel, o_tiw_addr => tiw_addr, o_tiw_data => tiw_data,
        o_tiw_be => tiw_be, i_tiw_ready => tiw_ready, i_tiw_miss => tiw_miss,
        o_ti_tiles => open, o_ti_pixels => open,
        o_tl_valid => tl_valid, o_tl_addr => tl_addr, i_tl_ready => tl_ready, i_tl_rsp => tl_rsp,
        i_tl_miss => tl_miss, i_tl_data => tl_data,
        clk => clk, i_reset => core_rst,
        i_valid => core_valid, o_ready => core_ready, i_path => vp_path, i_data => vp_data,
        i_gif_reset => gif_rst,
        o_mem_valid => cl_wr_valid, i_mem_ready => a_ready(1) or cl_wr_lane, o_mem_addr => cl_wr_addr,
        o_mem_z => cl_wr_z, o_mem2_valid => cl_wr2_valid, i_mem2_ready => cl_wr2_go, o_mem2_addr => cl_wr2_addr,
        o_mem2_be => cl_wr2_be, o_mem2_nmask => cl_wr2_nmask, o_mem2_data => cl_wr2_data,
        o_mem_be => cl_wr_be, o_mem_nmask => cl_wr_nmask, o_mem_data => cl_wr_data,
        o_rd_valid => cl_rd_valid, i_rd_ready => a_ready(2), o_rd_addr => cl_rd_addr,
        i_rd_valid => a_rvalid(2), i_rd_data => a_rdata, i_tc_inval => tc_inval,
        o_rd2_valid => cl_rd2_valid, o_rd2_addr => cl_rd2_addr, i_rd2_ready => cl_rd2_ready,
        i_rd2_valid => cl_rd2_rvalid, i_rd2_data => cl_rd2_rdata,
        o_idle => core_idle_raw, o_img_valid => open, o_flags => core_flags_s,
        o_prims => open, o_sprites => open, o_tris => open, o_lines => open, o_skipped => open,
        o_reads => open, o_tex_pix => open, o_img_qw => open, o_xfer_wr => open, o_clut_ld => open,
        i_perf_sel => r_perf_sel, o_perf => core_perf,
        o_q_valid => qc_valid, i_q_ready => qc_ready, o_q_x => qc_x, o_q_y => qc_y, o_q_mask => qc_mask,
        o_q_rgba => qc_rgba, o_q_z => qc_z, o_q_frame => q_frame, o_q_zbuf => q_zbuf, o_q_test => q_test,
        o_q_alpha => q_alpha, o_q_abe => q_abe, o_q_pabe => q_pabe, o_q_fba => q_fba, o_q_colclamp => q_colclamp,
        i_q_idle => qc_idle, i_q_hold => q_hold,
        o_t_valid => t_valid, o_t_addr => t_addr, i_t_ready => t_ready, i_t_rsp => t_rsp, i_t_data => t_data,
        i_t_line => t_line
      );

    u_events : entity work.gs_events
      port map (
        clk => clk, i_reset => core_rst, i_gif_reset => r_gif_unp_rst,
        i_take => core_take, i_path => vp_path, i_data => vp_data,
        i_core_idle => core_idle_raw,
        o_hold => ev_hold, o_pending => ev_pending,
        o_signal => ev_signal, o_finish => ev_finish,
        o_sig_we => ev_sig_we, o_sig_data => ev_sig_data, o_sig_mask => ev_sig_mask
      );

    -- the GIF idle rule needs an idle core and no event in the queue
    core_idle_s <= core_idle_raw and not ev_pending and not vp_busy;
  end generate g_core;

  -- counters of gs_mem: ports and register block (MEM_ACCESS to MEM_FILL)
  o_cnt_access <= mc_access;
  o_cnt_miss   <= mc_miss;
  o_cnt_wb     <= mc_wb;
  o_cnt_fill   <= mc_fill;

  g_no_core : if not CORE_EN generate
  begin
    vu_runs <= (others => '0'); vu_pairs <= (others => '0'); vu_unsup_r <= (others => '0');
    gif_ready_s   <= i_gif_ready;
    cl_wr_valid   <= i_core_wr_valid;
    cl_wr_addr    <= i_core_wr_addr;
    cl_wr_data    <= i_core_wr_data;
    cl_wr_be      <= i_core_wr_be;
    cl_wr_nmask   <= i_core_wr_nmask;
    cl_rd_valid   <= i_core_rd_valid;
    cl_rd_addr    <= i_core_rd_addr;
    core_idle_s   <= i_core_idle;
    core_idle_raw <= '0';
    core_flags_s  <= (others => '0');
    core_perf     <= (others => '0');
    ev_signal     <= i_core_signal;
    ev_finish     <= i_core_finish;
    ev_sig_we     <= i_core_sig_we;
    ev_sig_data   <= i_core_sig_data;
    ev_sig_mask   <= i_core_sig_mask;
  end generate g_no_core;

  ---------------------------------------------------------------------------
  -- display chain: gs_pcrtc (client 0) -> gs_fbout -> frame buffer
  ---------------------------------------------------------------------------
  u_pcrtc : entity work.gs_pcrtc
    generic map (MEM_VAR => true, FIFO_DEPTH => PCRTC_FIFO)
    port map (
      clk => clk, rst => rst, i_start => r_disp_start,
      i_pmode => r_pmode, i_smode2 => r_smode2, i_dispfb1 => r_dispfb1, i_dispfb2 => r_dispfb2,
      i_display1 => r_display1, i_display2 => r_display2, i_tv => r_disp_tv, i_pal => r_disp_pal,
      i_ready => fb_ready,
      o_busy => pc_busy, o_info_valid => open, o_active => open,
      o_width => pc_width, o_height => pc_height,
      o_rd_en => open, o_rd_addr => pc_addr, i_rd_data => a_rdata,
      o_rd_valid => pc_valid, i_rd_ready => a_ready(0), i_rd_rvalid => a_rvalid(0),
      o_valid => px_valid, o_sof => px_sof, o_eol => px_eol, o_eof => px_eof,
      o_r => px_r, o_g => px_g, o_b => px_b
    );

  u_fbout : entity work.gs_fbout
    generic map (FB_W => FB_W, FB_H => FB_H, STRIDE_BYTES => STRIDE_BYTES, H_REP => H_REP,
                 V_REP => V_REP, MAX_W => MAX_W, LINES => LINES, STALL_EN => STALL_EN)
    port map (
      clk => clk, rst => rst,
      i_valid => px_valid, i_sof => px_sof, i_eol => px_eol, i_eof => px_eof,
      i_r => px_r, i_g => px_g, i_b => px_b, i_width => pc_width, i_height => pc_height,
      o_ready => fb_ready,
      i_base0 => r_fb_base0, i_base1 => r_fb_base1,
      o_busy => fb_busy, o_frame_done => fb_done, o_frame_drop => fb_drop, o_front => fb_front,
      o_frame_cnt => fb_fcnt, o_drop_cnt => fb_dcnt,
      o_axi_awaddr => m_fb_axi_awaddr, o_axi_awlen => m_fb_axi_awlen, o_axi_awsize => m_fb_axi_awsize,
      o_axi_awburst => m_fb_axi_awburst, o_axi_awvalid => m_fb_axi_awvalid, i_axi_awready => m_fb_axi_awready,
      o_axi_wdata => m_fb_axi_wdata, o_axi_wstrb => m_fb_axi_wstrb, o_axi_wlast => m_fb_axi_wlast,
      o_axi_wvalid => m_fb_axi_wvalid, i_axi_wready => m_fb_axi_wready,
      i_axi_bresp => m_fb_axi_bresp, i_axi_bvalid => m_fb_axi_bvalid, o_axi_bready => m_fb_axi_bready
    );

  ---------------------------------------------------------------------------
  -- ties of the AXI signals that the units do not drive
  ---------------------------------------------------------------------------
  m_gif_axi_arlock  <= '0';
  m_gif_axi_arcache <= AXI_CACHE;
  m_gif_axi_arprot  <= "000";
  m_gif_axi_arqos   <= "0000";
  m_mem_axi_arlock  <= '0';
  m_mem_axi_arcache <= AXI_CACHE;
  m_mem_axi_arprot  <= "000";
  m_mem_axi_arqos   <= "0000";
  m_mem_axi_awlock  <= '0';
  m_mem_axi_awcache <= AXI_CACHE;
  m_mem_axi_awprot  <= "000";
  m_mem_axi_awqos   <= "0000";
  m_fb_axi_awlock   <= '0';
  m_fb_axi_awcache  <= AXI_CACHE;
  m_fb_axi_awprot   <= "000";
  m_fb_axi_awqos    <= "0000";
  m_p1_axi_arsize   <= "100";
  m_p1_axi_arburst  <= "01";
  m_p1_axi_arlock   <= '0';
  m_p1_axi_arcache  <= AXI_CACHE;
  m_p1_axi_arprot   <= "000";
  m_p1_axi_arqos    <= "0000";
  m_p1_axi_rready   <= '1';
  m_p1_axi_awsize   <= "100";
  m_p1_axi_awburst  <= "01";
  m_p1_axi_awlock   <= '0';
  m_p1_axi_awcache  <= AXI_CACHE;
  m_p1_axi_awprot   <= "000";
  m_p1_axi_awqos    <= "0000";
  m_p1_axi_wstrb    <= (others => '1');
  m_p1_axi_bready   <= '1';

end architecture rtl;
