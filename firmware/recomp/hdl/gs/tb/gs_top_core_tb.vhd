-------------------------------------------------------------------------------
-- Title      : Testbench of gs_top with the drawing core: GIF ring to picture (PLAN M5ag)
-- File       : gs_top_core_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-08
-------------------------------------------------------------------------------
-- Description:
-- gs_top has CORE_EN = true (gs_core and gs_events inside). The testbench drives gs_top like the Linux
-- driver does (gsfpga): an AXI4-Lite master writes the registers, a "software" writer puts the GIF quadwords
-- of a GS dump into the GIF ring in DDR, and moves GIF_WR_PTR. It reads GIF_RD_PTR and keeps one quadword free.
-- Three AXI slave models serve the three AXI masters of gs_top:
--   GS memory    axi_mem_model (random latency and gaps), at GS_BASE
--   GIF ring     slave in this file (read only, up to 4 open bursts, random timing), RING_QW quadwords
--   frame buffer slave in this file (write only, random timing, checks bursts and area)
-- The GS memory model is the DDR. It is set to 0 at the start.
--
-- Phase 1 (picture): the stimulus file (generic STIM, format of core_stimulus.cpp) gives the GIF quadwords of a
--   GS dump up to a VSYNC record. The driver starts the ring (GIF_BASE, GIF_SIZE, GIF_WR_PTR, GIF_CTRL) and sends
--   all quadwords. It waits for GIF_STATUS idle (ring empty and core idle), then for the memory (mem_idle).
--   MEM_CTRL flush writes all cache lines into the DDR model. The testbench writes the DDR model as text (MEMOUT,
--   "<word address, 5 hex digits> <data, 8 hex digits>" for each word that is not zero, the format of gs_core_tb).
--   core_picture.cpp makes the PPM picture of the CPU GS from this file. The same file also gives the
--   data for a compare with the memory of gs_core_tb (cmp). The generic REFMEM is a text file of this format (the
--   memory of the CPU GS from core_random, or the dump of gs_core_tb). The testbench then compares all words of the
--   DDR model with it (words that are not in the file are 0).
--   Display: the driver writes FB_BASE, PMODE, SMODE2, DISPFB, DISPLAY (the V line of the stimulus file) and
--   DISP_CTRL START. gs_pcrtc reads the GS memory through the same cache. gs_fbout writes the frame buffer. The
--   testbench compares the picture with the reference PPM (generic REFPPM, the live picture of the CPU GS)
--   and can write the picture as PPM (PPMOUT).
--   Checks: CORE_STATUS (PRESENT = 1, flags = 0 or allowed by ALLOW_FLAGS, idle = 1), no AXI error (MEM_STATUS,
--   GIF_STATUS), the write port of the core holds its request while the memory is not ready, the read port keeps
--   o_rd_valid (its address can change, see below), each read gets one response, o_gif_valid with an empty ring is '0'.
--   The read port of gs_core does not hold its address: if a texel read waits and a pixel read becomes ready, the
--   address changes. This is no error, because gs_memarb and the core use the handshake (valid and ready) of the same clock.
--   The monitor counts these changes.
-- Measurement (no check): the memory wait of the core in the stream (clocks where the arbiter does not take a
--   request of the core, clocks where the memory unit is not ready, misses of the memory unit). WARM_PAGES > 0: the
--   driver reads one word in each page 0 to WARM_PAGES - 1 through the host port before the stream (pages on chip
--   with MEM_ONCHIP). PERF_SKIP_QW > 0: the measurement starts after the first PERF_SKIP_QW quadwords. The report
--   also gives the differences of the 16 counters of gs_core (PERF_CORE) over the stream.
-- Phase 2 (events, only with EVENTS = true): hand-made GIF packets (PACKED A+D) through the same ring.
--   E1: a sprite, LABEL, SIGNAL and FINISH. The events must come in this order, after the last pixel write of the
--       sprite. CSR bit 0 and 1, SIGLBLID, W1C. GIF idle must not rise before the last event.
--   E2: a sprite and 30 events of all kinds (the queue of gs_events becomes full, the stream stops). All events
--       must come in the order of the stream with the right data. The hold must become active.
--   E3: a TRXDIR write with XDIR = 1 sets flag 7 of the core (CORE_STATUS). CSR RESET (pulse o_gs_reset) must
--       clear it (reset of the core). SIGLBLID is not changed by the reset.
--   E4: CSR RESET in the middle of a packet resets the GIF unpack state of the core and of gs_events. Two packets
--       with tags that look like FINISH and TRXDIR as A+D quadwords must give no event and no flag.
--   E5: IMAGE upload to PSMT4 (the core writes single nibbles, o_mem_nmask). Upload A fills 32 x 7 pixels with 0xF.
--       Upload B writes 21 x 7 random pixels from the odd column 5. A gs_addr in the testbench gives the byte and the
--       nibble of each pixel. After the flush all pixels in the DDR model must be right. The pixels at the border of B
--       keep 0xF (a write that uses the byte enable only would clear them).
--   E6: a display frame and a sprite of 128 x 128 pixels at the same time. Client 0 (gs_pcrtc) has the highest priority
--       at gs_memarb, thus the core waits for it. The frame must end (FB_COUNT, no drop, no AXI error), the core must write
--       all 16384 pixels (at least 4096 of them while gs_pcrtc is busy), and 64 pixels of the sprite in the DDR model must
--       have the colour of the sprite.
--   E7: CLUT after CSR RESET. IMAGE uploads of a CLUT A (16 entries PSMCT32, CSM1) and of a PSMT4 texture of 16 x 2
--       pixels (texel x has the index x). A textured sprite (DECAL, TCC 1) with CLD 2 loads the CLUT. Then an upload of
--       CLUT B to the same CBP. A sprite with CLD 0 must show A (no load). CSR RESET. A sprite with CLD 0 must show A:
--       the CPU GS keeps the CLUT buffer in soft_reset (gs.cpp). A last sprite with CLD 4 and the same CBP shows
--       the rule of CBP0: the CPU GS keeps CBP0 (a static variable) and skips the load (A). gs_core keeps CBP0 too
--       (KEEP_CBP of gs_clut, PLAN O12), thus the sprite must show A.
--   E8: GIF unpack reset (GIF_CTRL bit 1, ENABLE stays 1). A setup packet sets the drawing registers and vertex 0 of a
--       sprite. An open packet (20 loops, one LABEL quadword) follows. After the unpack reset, the two packets of E4
--       must give no event and no flag. A packet with RGBAQ and vertex 1 must then draw the sprite: the drawing
--       registers and the vertex queue did not change (a CSR RESET clears them).
--   E10 (after E7): texture cache and host port. A textured sprite puts the texture of E7 into the texture cache
--       of gs_core. The host port writes 0 into all words of the texture block. A second sprite with the same
--       texture must show the new texels (gs_top gives each write of the host port to the cache as i_tc_inval).
--   E9: memory clear (MEM_CTRL bit 1). The testbench flushes the cache and fills all words of the DDR model with a
--       pattern. The clear must show CLEAR_BUSY, then CLEAR_DONE (W1C). After a flush all 2**20 words of the DDR
--       model must be 0. A monitor checks that o_host_ready is '0' while the clear is busy. A sprite after the clear
--       must be drawn.
-- The testbench counts the checks. Each error is printed. The last lines are the report with "N checks, M errors"
-- and PASS. Any error ends with severity failure.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use std.textio.all;
use std.env.finish;
use work.axi_mem_pkg.all;
use work.axi_mem_store.all;

entity gs_top_core_tb is
  generic (
    STIM         : string   := "core_stimulus.txt";
    MEMOUT       : string   := "core_memory.txt";   -- DDR model after the flush, as text
    REFMEM       : string   := "";                  -- reference memory (same text format), "" = no memory compare
    REFPPM       : string   := "";                  -- reference picture (live PPM), "" = no display compare
    PPMOUT       : string   := "";                  -- picture of the frame buffer as PPM, "" = no file
    SEED         : positive := 1;
    -- GS memory model
    MAX_LAT      : natural  := 12;
    GAP_PCT      : natural  := 30;
    SET_BITS     : natural range 4 to 8 := 6;
    -- GS memory on chip (gs_top MEM_ONCHIP, gs_pcache)
    MEM_ONCHIP   : boolean  := false;
    PC_NU        : natural  := 384;
    PC_NBR       : natural  := 64;
    PC_NB        : positive := 4;
    PC_RD_PIPE   : natural  := 1;
    -- gs_top MEM_QUAD (gs_quad_path with the quad port of gs_core) and the options of gs_core
    MEM_QUAD     : boolean  := false;
    QTEX         : boolean  := true;
    TEX_COMPACT  : boolean  := false;
    LIN_FIXED    : boolean  := false;
    LIN_DIRECT   : boolean  := false;
    LIN_FASTSUB  : boolean  := false;
    LIN_SHORT    : boolean  := false;
    PIX_SHORT    : boolean  := false;
    SB_FAST      : boolean  := false;
    FAST_FP      : boolean  := false;
    TRI_COV      : boolean  := false;
    TEX_HUM      : boolean  := false;
    TEX_LINE     : boolean  := false;
    DUAL_WR      : boolean  := false;                    -- second write lane of gs_pcache (PLAN_PERFORMANCE S4)
    TILE         : boolean  := false;                    -- tile stage of gs_core and tile lane of gs_pcache (PLAN_PERFORMANCE S4 part 2)
    TRI_FIXED    : boolean  := false;                    -- gs_tri_dda in gs_core (PLAN_PERFORMANCE S5)
    TTILE        : boolean  := false;                    -- gs_ttile in gs_core (PLAN_PERFORMANCE S5)
    SPR_FIXED    : boolean  := false;                    -- SPRITE with texture through gs_tri_dda (PLAN_PERFORMANCE S6)
    TT_NOTEX     : boolean  := false;                    -- TRIANGLE without texture in tiles (PLAN_PERFORMANCE S7)
    TT_NEAR      : boolean  := false;                    -- nearest filter in tiles (PLAN_PERFORMANCE S7)
    TT_LANES     : positive := 2;                        -- texture lanes of gs_ttile (PLAN_PERFORMANCE S8)
    VU1_EN       : boolean  := false;                    -- VU1 in the GIF stream (vu1_port)
    VU_DOVL      : boolean  := false;                    -- DATA commands while a VU1 program runs (K194)
    VU_DUAL      : boolean  := false;                    -- two VU1 cores with speculation (K202, needs VU_DOVL)
    VU_FAST      : natural  := 0;                        -- faster VU1 core (VFAST of vu1_port)
    VU_PB_LOG2   : natural  := 0;                        -- pass buffer of vu1_port (K292, needs VU_DOVL)
    -- frame buffer slave
    FB_LAT       : natural  := 12;
    FB_GAP_PCT   : natural  := 30;
    FB_W         : positive := 640;
    FB_H         : positive := 512;
    STRIDE_BYTES : positive := 2560;
    MAX_W        : positive := 640;
    LINES        : positive := 8;
    -- GIF ring and slave
    GIF_LAT      : natural  := 12;
    GIF_GAP_PCT  : natural  := 30;
    GIF_BURST    : natural range 1 to 16 := 16;
    GIF_FIFO     : natural range 2 to 1024 := 32;
    RING_QW      : natural range 64 to 8192 := 1024;   -- quadwords of the ring (a ring of the driver)
    CHUNK_MAX    : natural  := 40;                     -- most quadwords of one GIF_WR_PTR update
    ALLOW_FLAGS  : natural  := 0;
    -- measurement of the memory wait (no effect on the checks)
    WARM_PAGES   : natural range 0 to 512 := 0;        -- host reads of the pages 0 to WARM_PAGES - 1 before the stream
    PERF_SKIP_QW : natural  := 0;                      -- the memory wait counts from this GIF quadword
    EVENTS       : boolean  := true;
    MAX_CLOCKS   : natural  := 2000000000;
    VERBOSE      : natural  := 0
  );
end entity gs_top_core_tb;

architecture sim of gs_top_core_tb is

  -- register offsets (gs_regs.h)
  constant C_OFF_ID          : natural := 16#000#;
  constant C_OFF_GIF_CTRL    : natural := 16#010#;
  constant C_OFF_GIF_STATUS  : natural := 16#014#;
  constant C_OFF_GIF_BASE    : natural := 16#018#;
  constant C_OFF_GIF_SIZE    : natural := 16#01C#;
  constant C_OFF_GIF_WR_PTR  : natural := 16#020#;
  constant C_OFF_GIF_RD_PTR  : natural := 16#024#;
  constant C_OFF_FB_BASE0    : natural := 16#030#;
  constant C_OFF_FB_BASE1    : natural := 16#034#;
  constant C_OFF_FB_STATUS   : natural := 16#038#;
  constant C_OFF_FB_COUNT    : natural := 16#03C#;
  constant C_OFF_MEM_CTRL    : natural := 16#040#;
  constant C_OFF_MEM_STATUS  : natural := 16#044#;
  constant C_OFF_DISP_CTRL   : natural := 16#050#;
  constant C_OFF_DISP_STATUS : natural := 16#054#;
  constant C_OFF_CORE_STATUS : natural := 16#070#;
  constant C_OFF_PMODE       : natural := 16#100#;
  constant C_OFF_SMODE2      : natural := 16#120#;
  constant C_OFF_DISPFB1     : natural := 16#170#;
  constant C_OFF_DISPLAY1    : natural := 16#180#;
  constant C_OFF_DISPFB2     : natural := 16#190#;
  constant C_OFF_DISPLAY2    : natural := 16#1A0#;
  constant C_OFF_CSR         : natural := 16#200#;
  constant C_OFF_SIGLBLID    : natural := 16#280#;

  -- address map of the test
  constant GS_BASE       : std_logic_vector(31 downto 0) := x"30000000";
  constant FB_ADDR0      : unsigned(31 downto 0) := x"70000000";
  constant BUF_BYTES     : natural := STRIDE_BYTES * FB_H;
  constant FB_ADDR1      : unsigned(31 downto 0) := FB_ADDR0 + to_unsigned(BUF_BYTES, 32);
  constant GIF_BASE_ADDR : unsigned(31 downto 0) := x"08000000";
  constant GIF_MEM_QW    : natural := RING_QW;

  type qw_arr_t is array (natural range <>) of std_logic_vector(127 downto 0);
  type qw_ptr_t is access qw_arr_t;

  function to_sl(b : boolean) return std_logic is
  begin
    if b then return '1'; else return '0'; end if;
  end function;

  signal clk, vclk : std_logic := '0';
  signal rst : std_logic := '1';

  -- AXI4-Lite master
  signal s_awaddr, s_araddr : std_logic_vector(11 downto 0) := (others => '0');
  signal s_awvalid, s_wvalid, s_bready, s_arvalid, s_rready : std_logic := '0';
  signal s_wdata   : std_logic_vector(31 downto 0) := (others => '0');
  signal s_wstrb   : std_logic_vector(3 downto 0) := "1111";
  signal s_awready, s_wready, s_bvalid, s_arready, s_rvalid : std_logic;
  signal s_bresp, s_rresp : std_logic_vector(1 downto 0);
  signal s_rdata   : std_logic_vector(31 downto 0);

  signal irq, gs_reset : std_logic;
  signal gif_valid : std_logic;
  signal gif_data : std_logic_vector(127 downto 0);
  signal cw_ready, cr_ready, cr_rvalid : std_logic;
  signal host_ready : std_logic;
  signal h_valid    : std_logic := '0';               -- host port: reads of WARM_PAGES
  signal h_addr     : std_logic_vector(19 downto 0) := (others => '0');
  signal h_we       : std_logic := '0';               -- host port: writes of E10
  signal h_wdata    : std_logic_vector(31 downto 0) := (others => '0');
  signal mem_rdata : std_logic_vector(31 downto 0);
  signal mem_idle : std_logic;
  signal cnt_access, cnt_miss, cnt_wb, cnt_fill : std_logic_vector(31 downto 0);

  -- AXI master 1: GIF ring
  signal g_araddr : std_logic_vector(31 downto 0);
  signal g_arlen : std_logic_vector(7 downto 0);
  signal g_arsize : std_logic_vector(2 downto 0);
  signal g_arburst : std_logic_vector(1 downto 0);
  signal g_arvalid, g_arready : std_logic;
  signal g_arlock : std_logic;
  signal g_arcache, g_arqos : std_logic_vector(3 downto 0);
  signal g_arprot : std_logic_vector(2 downto 0);
  signal g_rdata : std_logic_vector(127 downto 0) := (others => '0');
  signal g_rresp : std_logic_vector(1 downto 0) := "00";
  signal g_rlast, g_rvalid, g_rready : std_logic := '0';

  -- AXI master 2: GS memory
  signal d_araddr, d_awaddr : std_logic_vector(31 downto 0);
  signal d_arlen, d_awlen : std_logic_vector(7 downto 0);
  signal d_arsize, d_awsize : std_logic_vector(2 downto 0);
  signal d_arburst, d_awburst : std_logic_vector(1 downto 0);
  signal d_arvalid, d_arready, d_awvalid, d_awready : std_logic;
  signal d_arlock, d_awlock : std_logic;
  signal d_arcache, d_arqos, d_awcache, d_awqos : std_logic_vector(3 downto 0);
  signal d_arprot, d_awprot : std_logic_vector(2 downto 0);
  signal d_rdata, d_wdata : std_logic_vector(127 downto 0);
  signal d_rresp, d_bresp : std_logic_vector(1 downto 0);
  signal d_rlast, d_rvalid, d_rready, d_wlast, d_wvalid, d_wready, d_bvalid, d_bready : std_logic;
  signal d_wstrb : std_logic_vector(15 downto 0);

  -- AXI master 3: frame buffer
  signal fb_awaddr : std_logic_vector(31 downto 0);
  signal fb_awlen : std_logic_vector(7 downto 0);
  signal fb_awsize : std_logic_vector(2 downto 0);
  signal fb_awburst : std_logic_vector(1 downto 0);
  signal fb_awlock : std_logic;
  signal fb_awcache, fb_awqos : std_logic_vector(3 downto 0);
  signal fb_awprot : std_logic_vector(2 downto 0);
  signal fb_awvalid : std_logic;
  signal fb_awready, fb_wready, fb_bvalid : std_logic := '0';
  signal fb_wdata : std_logic_vector(127 downto 0);
  signal fb_wstrb : std_logic_vector(15 downto 0);
  signal fb_wlast, fb_wvalid, fb_bready : std_logic;
  signal fb_bresp : std_logic_vector(1 downto 0) := "00";

  -- unused outputs
  signal u_smode1, u_srfsh, u_synch1, u_synch2, u_syncv, u_extbuf, u_extdata, u_extwrite : std_logic_vector(63 downto 0);
  signal u_bgcolor, u_busdir, u_siglblid : std_logic_vector(63 downto 0);

  -- status of the slaves and monitors (signals for the main process)
  signal fb_open   : natural := 0;
  signal fb_err    : natural := 0;
  signal fb_bursts, fb_beats : natural := 0;
  signal gs_err    : natural := 0;
  signal gs_max_open, gs_bursts : natural := 0;
  signal mon_err   : natural := 0;                  -- errors of the monitors
  signal wr_n, rd_n, rsp_n : natural := 0;          -- write requests, read requests and read responses of the core
  -- memory wait of the core (cumulative from the start, see p_perf)
  signal pf_rd_blk, pf_wr_blk, pf_out, pf_m_stall : natural := 0;
  signal wr_last_clk : natural := 0;                -- clock of the last core write handshake
  signal hold_clk  : natural := 0;                  -- clocks with ev_hold = '1'
  signal idle_rises : natural := 0;                 -- rises of the GIF idle value (gif_idle in gs_top)
  signal idle_rise_clk : natural := 0;              -- clock of the last rise
  signal ev_n      : natural := 0;                  -- events seen at gs_regs
  signal wr_part, wr_nib : natural := 0;            -- core writes with byte enable /= 1111, with a nibble mask that splits a byte
  signal wr_ovl    : natural := 0;                  -- core writes in the clocks where gs_pcrtc is busy
  signal rd_chg    : natural := 0;                  -- clocks where the read request changed while the arbiter was not ready

  -- address unit of the testbench (E5): byte address and nibble of a PSMT4 pixel
  signal ra_valid  : std_logic := '0';
  signal ra_psm    : std_logic_vector(5 downto 0) := "010100";
  signal ra_bp     : std_logic_vector(13 downto 0) := (others => '0');
  signal ra_bw     : std_logic_vector(5 downto 0) := (others => '0');
  signal ra_x, ra_y : std_logic_vector(10 downto 0) := (others => '0');
  signal ra_ovalid, ra_nib : std_logic;
  signal ra_addr   : std_logic_vector(21 downto 0);

  -- protected memory of the frame buffer slave (two buffers)
  type fbmem_t is protected
    procedure init (n_in : natural);
    procedure setw (i : natural; v : std_logic_vector(31 downto 0));
    impure function getw (i : natural) return std_logic_vector;
  end protected fbmem_t;

  type fbmem_t is protected body
    type arr_t is array (natural range <>) of integer;
    type ptr_t is access arr_t;
    variable p : ptr_t;
    procedure init (n_in : natural) is
    begin
      p := new arr_t(0 to n_in - 1);
      for i in 0 to n_in - 1 loop p(i) := 0; end loop;
    end procedure;
    procedure setw (i : natural; v : std_logic_vector(31 downto 0)) is
    begin
      p(i) := to_integer(signed(v));
    end procedure;
    impure function getw (i : natural) return std_logic_vector is
    begin
      return std_logic_vector(to_signed(p(i), 32));
    end function;
  end protected body fbmem_t;

  shared variable fbm : fbmem_t;

  -- protected memory of the GIF ring slave (quadwords)
  type gifmem_t is protected
    procedure setq (i : natural; v : std_logic_vector(127 downto 0));
    impure function getq (i : natural) return std_logic_vector;
  end protected gifmem_t;

  type gifmem_t is protected body
    type arr_t is array (0 to GIF_MEM_QW - 1) of std_logic_vector(127 downto 0);
    variable a : arr_t := (others => x"DEADBEEFDEADBEEFDEADBEEFDEADBEEF");
    procedure setq (i : natural; v : std_logic_vector(127 downto 0)) is
    begin
      a(i) := v;
    end procedure;
    impure function getq (i : natural) return std_logic_vector is
    begin
      return a(i);
    end function;
  end protected body gifmem_t;

  shared variable gifm : gifmem_t;

  -- log of the events that gs_events gives to gs_regs
  -- kind: 0 SIGNAL, 1 FINISH, 2 LABEL
  type evlog_t is protected
    procedure clear;
    procedure add (k : natural; d : std_logic_vector(31 downto 0); m : std_logic_vector(31 downto 0);
                   t : natural; w : natural);
    impure function n return natural;
    impure function kind (i : natural) return natural;
    impure function data (i : natural) return std_logic_vector;
    impure function mask (i : natural) return std_logic_vector;
    impure function tclk (i : natural) return natural;
    impure function wcnt (i : natural) return natural;
  end protected evlog_t;

  type evlog_t is protected body
    constant MAXE : natural := 256;
    type nat_arr_t is array (0 to MAXE - 1) of natural;
    type int_arr_t is array (0 to MAXE - 1) of integer;
    variable kk, tt, ww : nat_arr_t;
    variable dd, mm : int_arr_t;
    variable cnt : natural := 0;
    procedure clear is
    begin
      cnt := 0;
    end procedure;
    procedure add (k : natural; d : std_logic_vector(31 downto 0); m : std_logic_vector(31 downto 0);
                   t : natural; w : natural) is
    begin
      if cnt < MAXE then
        kk(cnt) := k; dd(cnt) := to_integer(signed(d)); mm(cnt) := to_integer(signed(m));
        tt(cnt) := t; ww(cnt) := w;
        cnt := cnt + 1;
      end if;
    end procedure;
    impure function n return natural is begin return cnt; end function;
    impure function kind (i : natural) return natural is begin return kk(i); end function;
    impure function data (i : natural) return std_logic_vector is
    begin return std_logic_vector(to_signed(dd(i), 32)); end function;
    impure function mask (i : natural) return std_logic_vector is
    begin return std_logic_vector(to_signed(mm(i), 32)); end function;
    impure function tclk (i : natural) return natural is begin return tt(i); end function;
    impure function wcnt (i : natural) return natural is begin return ww(i); end function;
  end protected body evlog_t;

  shared variable evlog : evlog_t;      -- the events that gs_events gave
  shared variable exlog : evlog_t;      -- the events that the stream must give (scan of the quadwords)

  -- Read a hex number of a text line from position pos (skips blanks)
  procedure next_hex(s : in string; pos : inout integer; v : out unsigned(63 downto 0)) is
    variable acc : unsigned(63 downto 0) := (others => '0');
    variable c   : character;
    variable d   : integer;
  begin
    while pos <= s'high and s(pos) = ' ' loop pos := pos + 1; end loop;
    while pos <= s'high and s(pos) /= ' ' loop
      c := s(pos);
      if c >= '0' and c <= '9' then d := character'pos(c) - character'pos('0');
      elsif c >= 'a' and c <= 'f' then d := character'pos(c) - character'pos('a') + 10;
      elsif c >= 'A' and c <= 'F' then d := character'pos(c) - character'pos('A') + 10;
      else d := 0;
      end if;
      acc := acc(59 downto 0) & to_unsigned(d, 4);
      pos := pos + 1;
    end loop;
    v := acc;
  end procedure;

  -- GIF tag of a PACKED A+D packet with n register writes (EOP = 1)
  function ad_tag(n : natural) return std_logic_vector is
    variable t : std_logic_vector(127 downto 0) := (others => '0');
  begin
    t(14 downto 0)   := std_logic_vector(to_unsigned(n, 15));
    t(15)            := '1';
    t(63 downto 60)  := x"1";
    t(67 downto 64)  := x"E";
    return t;
  end function;

  -- GIF tag of a PACKED packet with n loops, one register descriptor and the given REGS byte (bits 71..64)
  function tag_regs(n : natural; regs : natural) return std_logic_vector is
    variable t : std_logic_vector(127 downto 0) := (others => '0');
  begin
    t(14 downto 0)   := std_logic_vector(to_unsigned(n, 15));
    t(15)            := '1';
    t(63 downto 60)  := x"1";
    t(71 downto 64)  := std_logic_vector(to_unsigned(regs, 8));
    return t;
  end function;

  -- GIF tag of an IMAGE packet (FLG = 2) with n data quadwords (EOP = 1)
  function img_tag(n : natural) return std_logic_vector is
    variable t : std_logic_vector(127 downto 0) := (others => '0');
  begin
    t(14 downto 0)   := std_logic_vector(to_unsigned(n, 15));
    t(15)            := '1';
    t(59 downto 58)  := "10";
    return t;
  end function;

  -- one A+D quadword: the register address in bits 71..64, the data in bits 63..0
  function ad(a : natural; d : std_logic_vector(63 downto 0)) return std_logic_vector is
    variable q : std_logic_vector(127 downto 0) := (others => '0');
  begin
    q(63 downto 0)  := d;
    q(71 downto 64) := std_logic_vector(to_unsigned(a, 8));
    return q;
  end function;

  -- the value of SIGNAL and LABEL: id in bits 31..0, mask in bits 63..32
  function idm(id : std_logic_vector(31 downto 0); m : std_logic_vector(31 downto 0)) return std_logic_vector is
  begin
    return m & id;
  end function;

  -- values of the events of E2 (k is the number of the event)
  function sig_id(k : natural) return std_logic_vector is
  begin
    return std_logic_vector(unsigned'(x"C0DE0000") + to_unsigned(k, 32));
  end function;
  function sig_mask(k : natural) return std_logic_vector is
  begin
    return std_logic_vector(unsigned'(x"FFFF0000") - to_unsigned(k * 257, 32));
  end function;
  function lbl_id(k : natural) return std_logic_vector is
  begin
    return std_logic_vector(unsigned'(x"00A50000") + to_unsigned(k * 3, 32));
  end function;
  function lbl_mask(k : natural) return std_logic_vector is
  begin
    return std_logic_vector(unsigned'(x"00FF00FF") + to_unsigned(k * 4096, 32));
  end function;

begin

  -- clk and the VU clock (clk divided by 2) change in the same delta cycle
  p_clk : process
  begin
    wait for 5 ns;
    loop
      clk <= '1'; vclk <= '1'; wait for 5 ns;
      clk <= '0'; wait for 5 ns;
      clk <= '1'; vclk <= '0'; wait for 5 ns;
      clk <= '0'; wait for 5 ns;
    end loop;
  end process;

  ---------------------------------------------------------------------------
  -- unit under test
  ---------------------------------------------------------------------------
  u_dut : entity work.gs_top
    generic map (
      FB_W => FB_W, FB_H => FB_H, STRIDE_BYTES => STRIDE_BYTES, H_REP => 1, V_REP => 1,
      MAX_W => MAX_W, LINES => LINES, STALL_EN => true, SET_BITS => SET_BITS, GS_MEM_BASE => GS_BASE,
      MEM_ONCHIP => MEM_ONCHIP, PC_NU => PC_NU, PC_NBR => PC_NBR, PC_NB => PC_NB, PC_RD_PIPE => PC_RD_PIPE,
      MEM_QUAD => MEM_QUAD, QTEX => QTEX, TEX_COMPACT => TEX_COMPACT, LIN_FIXED => LIN_FIXED, LIN_DIRECT => LIN_DIRECT, LIN_FASTSUB => LIN_FASTSUB, LIN_SHORT => LIN_SHORT, PIX_SHORT => PIX_SHORT, SB_FAST => SB_FAST, FAST_FP => FAST_FP, TEX_HUM => TEX_HUM, TRI_COV => TRI_COV, TEX_LINE => TEX_LINE, DUAL_WR => DUAL_WR, TILE => TILE, TRI_FIXED => TRI_FIXED, TTILE => TTILE, SPR_FIXED => SPR_FIXED, TT_NOTEX => TT_NOTEX, TT_NEAR => TT_NEAR, TT_LANES => TT_LANES, VU1_EN => VU1_EN, VU_DOVL => VU_DOVL, VU_DUAL => VU_DUAL, VU_FAST => VU_FAST, VU_PB_LOG2 => VU_PB_LOG2,
      GIF_BURST => GIF_BURST, GIF_FIFO => GIF_FIFO, VT_ENABLE => false, CORE_EN => true
    )
    port map (
      clk => clk, vclk => vclk, rst => rst,
      s_axi_awaddr => s_awaddr, s_axi_awvalid => s_awvalid, s_axi_awready => s_awready,
      s_axi_wdata => s_wdata, s_axi_wstrb => s_wstrb, s_axi_wvalid => s_wvalid, s_axi_wready => s_wready,
      s_axi_bresp => s_bresp, s_axi_bvalid => s_bvalid, s_axi_bready => s_bready,
      s_axi_araddr => s_araddr, s_axi_arvalid => s_arvalid, s_axi_arready => s_arready,
      s_axi_rdata => s_rdata, s_axi_rresp => s_rresp, s_axi_rvalid => s_rvalid, s_axi_rready => s_rready,
      o_irq => irq, o_gs_reset => gs_reset,
      o_gif_valid => gif_valid, i_gif_ready => '0', o_gif_data => gif_data,
      o_core_wr_ready => cw_ready, o_core_rd_ready => cr_ready, o_core_rd_rvalid => cr_rvalid,
      i_host_valid => h_valid, i_host_addr => h_addr, o_host_ready => host_ready,
      i_host_we => h_we, i_host_wdata => h_wdata,
      o_mem_rdata => mem_rdata, o_mem_idle => mem_idle,
      o_cnt_access => cnt_access, o_cnt_miss => cnt_miss, o_cnt_wb => cnt_wb, o_cnt_fill => cnt_fill,
      o_smode1 => u_smode1, o_srfsh => u_srfsh, o_synch1 => u_synch1, o_synch2 => u_synch2,
      o_syncv => u_syncv, o_extbuf => u_extbuf, o_extdata => u_extdata, o_extwrite => u_extwrite,
      o_bgcolor => u_bgcolor, o_busdir => u_busdir, o_siglblid => u_siglblid,
      m_gif_axi_araddr => g_araddr, m_gif_axi_arlen => g_arlen, m_gif_axi_arsize => g_arsize,
      m_gif_axi_arburst => g_arburst, m_gif_axi_arlock => g_arlock, m_gif_axi_arcache => g_arcache,
      m_gif_axi_arprot => g_arprot, m_gif_axi_arqos => g_arqos, m_gif_axi_arvalid => g_arvalid,
      m_gif_axi_arready => g_arready, m_gif_axi_rdata => g_rdata, m_gif_axi_rresp => g_rresp,
      m_gif_axi_rlast => g_rlast, m_gif_axi_rvalid => g_rvalid, m_gif_axi_rready => g_rready,
      m_mem_axi_araddr => d_araddr, m_mem_axi_arlen => d_arlen, m_mem_axi_arsize => d_arsize,
      m_mem_axi_arburst => d_arburst, m_mem_axi_arlock => d_arlock, m_mem_axi_arcache => d_arcache,
      m_mem_axi_arprot => d_arprot, m_mem_axi_arqos => d_arqos, m_mem_axi_arvalid => d_arvalid,
      m_mem_axi_arready => d_arready, m_mem_axi_rdata => d_rdata, m_mem_axi_rresp => d_rresp,
      m_mem_axi_rlast => d_rlast, m_mem_axi_rvalid => d_rvalid, m_mem_axi_rready => d_rready,
      m_mem_axi_awaddr => d_awaddr, m_mem_axi_awlen => d_awlen, m_mem_axi_awsize => d_awsize,
      m_mem_axi_awburst => d_awburst, m_mem_axi_awlock => d_awlock, m_mem_axi_awcache => d_awcache,
      m_mem_axi_awprot => d_awprot, m_mem_axi_awqos => d_awqos, m_mem_axi_awvalid => d_awvalid,
      m_mem_axi_awready => d_awready, m_mem_axi_wdata => d_wdata, m_mem_axi_wstrb => d_wstrb,
      m_mem_axi_wlast => d_wlast, m_mem_axi_wvalid => d_wvalid, m_mem_axi_wready => d_wready,
      m_mem_axi_bresp => d_bresp, m_mem_axi_bvalid => d_bvalid, m_mem_axi_bready => d_bready,
      m_fb_axi_awaddr => fb_awaddr, m_fb_axi_awlen => fb_awlen, m_fb_axi_awsize => fb_awsize,
      m_fb_axi_awburst => fb_awburst, m_fb_axi_awlock => fb_awlock, m_fb_axi_awcache => fb_awcache,
      m_fb_axi_awprot => fb_awprot, m_fb_axi_awqos => fb_awqos, m_fb_axi_awvalid => fb_awvalid,
      m_fb_axi_awready => fb_awready, m_fb_axi_wdata => fb_wdata, m_fb_axi_wstrb => fb_wstrb,
      m_fb_axi_wlast => fb_wlast, m_fb_axi_wvalid => fb_wvalid, m_fb_axi_wready => fb_wready,
      m_fb_axi_bresp => fb_bresp, m_fb_axi_bvalid => fb_bvalid, m_fb_axi_bready => fb_bready
    );

  u_ref_addr : entity work.gs_addr
    port map (
      clk => clk, i_valid => ra_valid, i_psm => ra_psm, i_bp => ra_bp, i_bw => ra_bw, i_x => ra_x, i_y => ra_y,
      o_valid => ra_ovalid, o_addr => ra_addr, o_nibble => ra_nib, o_size => open
    );

  u_ddr : entity work.axi_mem_model
    generic map (SEED => SEED, MAX_LAT => MAX_LAT, GAP_PCT => GAP_PCT, C_BASE => GS_BASE)
    port map (
      clk => clk,
      i_axi_araddr => d_araddr, i_axi_arlen => d_arlen, i_axi_arsize => d_arsize,
      i_axi_arburst => d_arburst, i_axi_arvalid => d_arvalid, o_axi_arready => d_arready,
      o_axi_rdata => d_rdata, o_axi_rresp => d_rresp, o_axi_rlast => d_rlast,
      o_axi_rvalid => d_rvalid, i_axi_rready => d_rready,
      i_axi_awaddr => d_awaddr, i_axi_awlen => d_awlen, i_axi_awsize => d_awsize,
      i_axi_awburst => d_awburst, i_axi_awvalid => d_awvalid, o_axi_awready => d_awready,
      i_axi_wdata => d_wdata, i_axi_wstrb => d_wstrb, i_axi_wlast => d_wlast,
      i_axi_wvalid => d_wvalid, o_axi_wready => d_wready,
      o_axi_bresp => d_bresp, o_axi_bvalid => d_bvalid, i_axi_bready => d_bready
    );

  ---------------------------------------------------------------------------
  -- ties that the top level must give
  ---------------------------------------------------------------------------
  p_ties : process (clk)
  begin
    if rising_edge(clk) then
      assert g_arlock = '0' and g_arcache = "0011" and g_arprot = "000" and g_arqos = "0000"
        report "FAIL gs_top: ties of the GIF AXI port" severity failure;
      assert d_arlock = '0' and d_arcache = "0011" and d_arprot = "000" and d_arqos = "0000"
         and d_awlock = '0' and d_awcache = "0011" and d_awprot = "000" and d_awqos = "0000"
        report "FAIL gs_top: ties of the GS memory AXI port" severity failure;
      assert fb_awlock = '0' and fb_awcache = "0011" and fb_awprot = "000" and fb_awqos = "0000"
        report "FAIL gs_top: ties of the frame buffer AXI port" severity failure;
    end if;
  end process p_ties;

  ---------------------------------------------------------------------------
  -- monitor: request ports of the core, events, GIF idle (signals inside gs_top, external names)
  ---------------------------------------------------------------------------
  p_mon : process (clk)
    alias wr_valid_a  is <<signal .gs_top_core_tb.u_dut.cl_wr_valid : std_logic>>;
    alias wr_addr_a   is <<signal .gs_top_core_tb.u_dut.cl_wr_addr : std_logic_vector(19 downto 0)>>;
    alias wr_data_a   is <<signal .gs_top_core_tb.u_dut.cl_wr_data : std_logic_vector(31 downto 0)>>;
    alias wr_be_a     is <<signal .gs_top_core_tb.u_dut.cl_wr_be : std_logic_vector(3 downto 0)>>;
    alias wr_nmask_a  is <<signal .gs_top_core_tb.u_dut.cl_wr_nmask : std_logic_vector(7 downto 0)>>;
    alias rd_valid_a  is <<signal .gs_top_core_tb.u_dut.cl_rd_valid : std_logic>>;
    alias rd_addr_a   is <<signal .gs_top_core_tb.u_dut.cl_rd_addr : std_logic_vector(19 downto 0)>>;
    alias ev_signal_a is <<signal .gs_top_core_tb.u_dut.ev_signal : std_logic>>;
    alias ev_finish_a is <<signal .gs_top_core_tb.u_dut.ev_finish : std_logic>>;
    alias ev_we_a     is <<signal .gs_top_core_tb.u_dut.ev_sig_we : std_logic_vector(1 downto 0)>>;
    alias ev_data_a   is <<signal .gs_top_core_tb.u_dut.ev_sig_data : std_logic_vector(31 downto 0)>>;
    alias ev_mask_a   is <<signal .gs_top_core_tb.u_dut.ev_sig_mask : std_logic_vector(31 downto 0)>>;
    alias gif_idle_a  is <<signal .gs_top_core_tb.u_dut.gif_idle : std_logic>>;
    alias hold_a      is <<signal .gs_top_core_tb.u_dut.g_core.ev_hold : std_logic>>;
    alias pcbusy_a    is <<signal .gs_top_core_tb.u_dut.pc_busy : std_logic>>;
    alias clrbusy_a   is <<signal .gs_top_core_tb.u_dut.clr_busy : std_logic>>;
    variable e        : natural := 0;
    variable nw, nr, ns, nh, nev, nerr : natural := 0;
    variable lw       : natural := 0;
    variable w_held   : boolean := false;
    variable r_held   : boolean := false;
    variable w_a      : std_logic_vector(19 downto 0);
    variable w_d      : std_logic_vector(31 downto 0);
    variable w_b      : std_logic_vector(3 downto 0);
    variable w_m      : std_logic_vector(7 downto 0);
    variable r_a      : std_logic_vector(19 downto 0);
    variable idle_q   : std_logic := '0';
    variable nri      : natural := 0;
    variable ric      : natural := 0;
    variable nchg     : natural := 0;
    variable npb, npn : natural := 0;                 -- core writes with a part of the word / with a nibble mask
    variable nib      : boolean := false;
    variable nov      : natural := 0;                 -- core writes while gs_pcrtc is busy
    variable msg      : line;

    procedure merr(t : string) is
    begin
      nerr := nerr + 1;
      if nerr <= 10 then
        write(msg, string'("ERROR monitor: ") & t);
        writeline(output, msg);
      end if;
    end procedure;
  begin
    if rising_edge(clk) then
      e := e + 1;
      -- core write port (client 1): hold of the request while the arbiter is not ready
      if w_held then
        if wr_valid_a /= '1' then merr("o_mem_valid of the core fell without a handshake");
        elsif wr_addr_a /= w_a or wr_data_a /= w_d or wr_be_a /= w_b or wr_nmask_a /= w_m then
          merr("write request of the core changed while the arbiter was not ready");
        end if;
      end if;
      w_held := false;
      if wr_valid_a = '1' then
        if cw_ready = '1' then
          nw := nw + 1;
          lw := e;
          if pcbusy_a = '1' then nov := nov + 1; end if;
          if wr_be_a = "0000" or wr_nmask_a = x"00" then merr("core write without byte enable"); end if;
          if wr_be_a /= "1111" then npb := npb + 1; end if;
          for k in 0 to 3 loop
            if wr_nmask_a(2 * k) /= wr_nmask_a(2 * k + 1) then nib := true; end if;
          end loop;
          if nib then npn := npn + 1; end if;
          nib := false;
        else
          w_held := true; w_a := wr_addr_a; w_d := wr_data_a; w_b := wr_be_a; w_m := wr_nmask_a;
        end if;
      end if;
      -- core read port (client 2)
      if r_held then
        if rd_valid_a /= '1' then
          merr("o_rd_valid of the core fell without a handshake");
        elsif rd_addr_a /= r_a then
          nchg := nchg + 1;       -- not an error: the core changes between the pixel read and the texel read
        end if;
      end if;
      r_held := false;
      if rd_valid_a = '1' then
        if cr_ready = '1' then nr := nr + 1; else r_held := true; r_a := rd_addr_a; end if;
      end if;
      if cr_rvalid = '1' then
        ns := ns + 1;
        if ns > nr then merr("read response without a request"); end if;
      end if;
      -- events at gs_regs (outputs of gs_events)
      if ev_we_a = "11" then merr("SIGLBLID update of both words in one clock"); end if;
      if ev_signal_a = '1' then
        if ev_we_a /= "01" then merr("SIGNAL without the SIGID update"); end if;
        evlog.add(0, ev_data_a, ev_mask_a, e, nw);
        nev := nev + 1;
      elsif ev_we_a = "01" then
        merr("SIGID update without SIGNAL");
      end if;
      if ev_finish_a = '1' then
        if ev_we_a /= "00" then merr("FINISH with an update of SIGLBLID"); end if;
        evlog.add(1, x"00000000", x"00000000", e, nw);
        nev := nev + 1;
      end if;
      if ev_we_a = "10" then
        evlog.add(2, ev_data_a, ev_mask_a, e, nw);
        nev := nev + 1;
      end if;
      if hold_a = '1' then nh := nh + 1; end if;
      -- the host port is blocked while the memory clear is busy
      if clrbusy_a = '1' and host_ready = '1' then merr("o_host_ready is 1 while the memory clear is busy"); end if;
      -- rise of the GIF idle value
      if gif_idle_a = '1' and idle_q = '0' then
        nri := nri + 1;
        ric := e;
      end if;
      idle_q := gif_idle_a;
      wr_n <= nw; rd_n <= nr; rsp_n <= ns; wr_last_clk <= lw; hold_clk <= nh; ev_n <= nev;
      mon_err <= nerr; idle_rises <= nri; idle_rise_clk <= ric; rd_chg <= nchg; wr_part <= npb; wr_nib <= npn; wr_ovl <= nov;
    end if;
  end process p_mon;

  ---------------------------------------------------------------------------
  -- memory wait of the core (measurement, no check): clocks with a read request or a write request of the core
  -- that the arbiter does not take, the sum of the open reads in each clock (mean read latency = sum / reads),
  -- and clocks with a request at the memory unit (gs_mem or gs_pcache) and o_ready = '0'
  ---------------------------------------------------------------------------
  p_perf : process (clk)
    alias wr_valid_p is <<signal .gs_top_core_tb.u_dut.cl_wr_valid : std_logic>>;
    alias rd_valid_p is <<signal .gs_top_core_tb.u_dut.cl_rd_valid : std_logic>>;
    alias m_valid_p  is <<signal .gs_top_core_tb.u_dut.m_valid : std_logic>>;
    alias m_ready_p  is <<signal .gs_top_core_tb.u_dut.m_ready : std_logic>>;
  begin
    if rising_edge(clk) then
      if rd_valid_p = '1' and cr_ready = '0' then pf_rd_blk <= pf_rd_blk + 1; end if;
      if wr_valid_p = '1' and cw_ready = '0' then pf_wr_blk <= pf_wr_blk + 1; end if;
      if m_valid_p = '1' and m_ready_p = '0' then pf_m_stall <= pf_m_stall + 1; end if;
      pf_out <= pf_out + (rd_n - rsp_n);
    end if;
  end process p_perf;

  ---------------------------------------------------------------------------
  -- AXI4 read slave of the GIF ring
  ---------------------------------------------------------------------------
  p_gif : process
    constant QD : natural := 4;
    type qa_t is array (0 to QD - 1) of unsigned(31 downto 0);
    type ql_t is array (0 to QD - 1) of natural;
    variable q_a    : qa_t;
    variable q_l, q_t : ql_t;
    variable q_h, q_n : natural := 0;
    variable beat   : natural := 0;
    variable now_c  : natural := 0;
    variable offer  : boolean := false;
    variable s1     : positive := SEED + 701;
    variable s2     : positive := 17;
    variable u      : real;
    variable off    : unsigned(31 downto 0);
    variable len    : natural;
    variable errs, nbur, mx : natural := 0;
    variable m      : line;

    procedure verr(msg : string) is
    begin
      errs := errs + 1;
      if errs <= 10 then
        write(m, string'("ERROR GIF slave: ") & msg);
        writeline(output, m);
      end if;
    end procedure;
  begin
    g_arready <= '0';
    g_rvalid  <= '0';
    g_rlast   <= '0';
    loop
      wait until rising_edge(clk);
      now_c := now_c + 1;
      -- read address handshake (values before the edge)
      if g_arvalid = '1' and g_arready = '1' then
        len := to_integer(unsigned(g_arlen)) + 1;
        if g_arburst /= "01" then verr("burst is not INCR"); end if;
        if g_arsize /= "100" then verr("size is not 16 bytes"); end if;
        if to_integer(unsigned(g_araddr(11 downto 0))) + len * 16 > 4096 then verr("burst crosses 4 KiB"); end if;
        if g_araddr(3 downto 0) /= "0000" then verr("address is not aligned"); end if;
        if unsigned(g_araddr) < GIF_BASE_ADDR or
           unsigned(g_araddr) - GIF_BASE_ADDR + to_unsigned(len * 16, 32) > to_unsigned(GIF_MEM_QW * 16, 32) then
          verr("burst outside the memory");
          off := (others => '0');
        else
          off := unsigned(g_araddr) - GIF_BASE_ADDR;
        end if;
        q_a((q_h + q_n) mod QD) := off;
        q_l((q_h + q_n) mod QD) := len;
        uniform(s1, s2, u);
        q_t((q_h + q_n) mod QD) := now_c + natural(floor(u * real(GIF_LAT + 1)));
        q_n := q_n + 1;
        nbur := nbur + 1;
        if q_n > mx then mx := q_n; end if;
      end if;
      -- read data handshake
      if offer and g_rready = '1' then
        offer := false;
        if beat = q_l(q_h) - 1 then
          beat := 0;
          q_h := (q_h + 1) mod QD;
          q_n := q_n - 1;
        else
          beat := beat + 1;
        end if;
      end if;
      -- outputs for the next clock
      uniform(s1, s2, u);
      if q_n < QD and u * 100.0 >= real(GIF_GAP_PCT) then g_arready <= '1'; else g_arready <= '0'; end if;
      if not offer and q_n > 0 and q_t(q_h) <= now_c then
        uniform(s1, s2, u);
        if u * 100.0 >= real(GIF_GAP_PCT) then
          g_rdata  <= gifm.getq(to_integer(q_a(q_h)(31 downto 4)) + beat);
          g_rresp  <= "00";
          if beat = q_l(q_h) - 1 then g_rlast <= '1'; else g_rlast <= '0'; end if;
          g_rvalid <= '1';
          offer := true;
        end if;
      end if;
      if not offer then
        g_rvalid <= '0';
        g_rlast  <= '0';
      end if;
      gs_err      <= errs;
      gs_bursts   <= nbur;
      gs_max_open <= mx;
    end loop;
  end process p_gif;

  ---------------------------------------------------------------------------
  -- AXI4 write slave of the frame buffer (checks the bursts and the area)
  ---------------------------------------------------------------------------
  p_fb : process
    constant QD : natural := 8;
    type qa_t is array (0 to QD - 1) of unsigned(31 downto 0);
    type ql_t is array (0 to QD - 1) of natural;
    variable aq_a   : qa_t;
    variable aq_l   : ql_t;
    variable aq_h, aq_n : natural := 0;
    variable bq_d   : ql_t;
    variable bq_h, bq_n : natural := 0;
    variable now_c  : natural := 0;
    variable beat   : natural := 0;
    variable bv     : boolean := false;
    variable s1     : positive := SEED + 211;
    variable s2     : positive := 9;
    variable u      : real;
    variable addr   : unsigned(31 downto 0);
    variable len    : natural;
    variable wa     : natural;
    variable wv     : std_logic_vector(31 downto 0);
    variable errs   : natural := 0;
    variable nbur, nbeat : natural := 0;
    variable m      : line;

    procedure verr(msg : string) is
    begin
      errs := errs + 1;
      if errs <= 10 then
        write(m, string'("ERROR fb slave: ") & msg);
        writeline(output, m);
      end if;
    end procedure;
  begin
    fb_awready <= '0';
    fb_wready  <= '0';
    fb_bvalid  <= '0';
    fb_bresp   <= "00";
    fbm.init(2 * (BUF_BYTES / 4));
    loop
      wait until rising_edge(clk);
      now_c := now_c + 1;
      -- handshakes (values before the edge)
      if fb_awvalid = '1' and fb_awready = '1' then
        len := to_integer(unsigned(fb_awlen)) + 1;
        if fb_awburst /= "01" then verr("burst is not INCR"); end if;
        if fb_awsize /= "100" then verr("size is not 16 bytes"); end if;
        if to_integer(unsigned(fb_awaddr(11 downto 0))) + len * 16 > 4096 then verr("burst crosses 4 KiB"); end if;
        if fb_awaddr(3 downto 0) /= "0000" then verr("address is not aligned"); end if;
        if unsigned(fb_awaddr) < FB_ADDR0 or
           unsigned(fb_awaddr) - FB_ADDR0 + to_unsigned(len * 16, 32) > to_unsigned(2 * BUF_BYTES, 32) then
          verr("burst is outside the two buffers");
          addr := (others => '0');
        else
          addr := unsigned(fb_awaddr) - FB_ADDR0;
        end if;
        aq_a((aq_h + aq_n) mod QD) := addr;
        aq_l((aq_h + aq_n) mod QD) := len;
        aq_n := aq_n + 1;
        nbur := nbur + 1;
      end if;
      if fb_wvalid = '1' and fb_wready = '1' then
        if aq_n = 0 then
          verr("W beat without a burst");
        else
          addr := aq_a(aq_h);
          len  := aq_l(aq_h);
          wa   := to_integer(addr) + 16 * beat;
          if wa + 16 <= 2 * BUF_BYTES then
            for k in 0 to 3 loop
              if fb_wstrb(4 * k + 3 downto 4 * k) /= "0000" then
                if fb_wstrb(4 * k + 3 downto 4 * k) /= "1111" then verr("partial strobe in a word"); end if;
                wv := fb_wdata(32 * k + 31 downto 32 * k);
                fbm.setw((wa + 4 * k) / 4, wv);
              end if;
            end loop;
          end if;
          nbeat := nbeat + 1;
          if (fb_wlast = '1') /= (beat = len - 1) then verr("WLAST wrong"); end if;
          if beat = len - 1 then
            beat := 0;
            aq_h := (aq_h + 1) mod QD;
            aq_n := aq_n - 1;
            uniform(s1, s2, u);
            bq_d((bq_h + bq_n) mod QD) := now_c + natural(floor(u * real(FB_LAT + 1)));
            bq_n := bq_n + 1;
          else
            beat := beat + 1;
          end if;
        end if;
      end if;
      if fb_bvalid = '1' and fb_bready = '1' then
        bv := false;
        bq_h := (bq_h + 1) mod QD;
        bq_n := bq_n - 1;
      end if;
      -- outputs for the next clock
      uniform(s1, s2, u);
      if aq_n + bq_n < QD - 1 and u * 100.0 >= real(FB_GAP_PCT) then fb_awready <= '1'; else fb_awready <= '0'; end if;
      uniform(s1, s2, u);
      if aq_n > 0 and bq_n < QD - 1 and u * 100.0 >= real(FB_GAP_PCT) then fb_wready <= '1'; else fb_wready <= '0'; end if;
      if not bv and bq_n > 0 and bq_d(bq_h) <= now_c then
        fb_bvalid <= '1';
        fb_bresp  <= "00";
        bv := true;
      else
        if not bv then fb_bvalid <= '0'; end if;
      end if;
      fb_open   <= aq_n + bq_n;
      fb_err    <= errs;
      fb_bursts <= nbur;
      fb_beats  <= nbeat;
    end loop;
  end process p_fb;

  ---------------------------------------------------------------------------
  -- main process: the driver and all checks
  ---------------------------------------------------------------------------
  main : process
    type char_file_t is file of character;
    file f    : text;
    file ppm  : char_file_t;
    variable fstat  : file_open_status;
    variable gq     : qw_ptr_t;
    variable nq     : natural := 0;
    variable l      : line;
    variable tag    : character;
    variable path   : integer;
    variable data   : std_logic_vector(127 downto 0);
    variable pos    : integer;
    variable v      : unsigned(63 downto 0);
    variable vline_found : boolean := false;
    variable pmode, smode2, fb1, fb2, d1, d2 : std_logic_vector(63 downto 0);
    variable crt_mode, v_pal : natural := 0;
    variable e_tv, e_pal : std_logic;
    variable n_z, n_x, n_r : natural := 0;
    variable seen_g : boolean := false;
    variable clocks : natural := 0;
    variable nchk, nerr : natural := 0;
    variable s1     : positive := SEED + 901;
    variable s2     : positive := 23;
    variable u      : real;
    variable wp     : natural := 0;                       -- write pointer of the driver (quadwords)
    variable rq     : natural := RING_QW;
    variable x1, x2 : std_logic_vector(31 downto 0);
    variable saw_busy : boolean;
    variable t0     : natural;
    type pf_arr_t is array (0 to 4) of natural;
    variable pf0    : pf_arr_t;
    variable pf_miss0 : natural;
    type pc_arr_t is array (0 to 15) of unsigned(31 downto 0);
    variable pc0    : pc_arr_t;
    variable pcx    : std_logic_vector(31 downto 0);
    variable pc_line : line;
    function mem_kind return string is
    begin
      if MEM_QUAD then return "gs_quad_path"; end if;
      if MEM_ONCHIP then return "gs_pcache"; end if;
      return "gs_mem";
    end function;
    variable nzero  : natural;
    variable w32    : std_logic_vector(31 downto 0);
    variable fw, fh, front : natural;
    alias pc_w_a is <<signal .gs_top_core_tb.u_dut.pc_width : std_logic_vector(11 downto 0)>>;
    alias pc_h_a is <<signal .gs_top_core_tb.u_dut.pc_height : std_logic_vector(11 downto 0)>>;
    variable ev0, wr0 : natural;
    type nib_arr_t is array (0 to 31, 0 to 7) of natural;
    variable px4    : nib_arr_t;                          -- expected PSMT4 pixels of E5 (x, y)
    variable bq     : qw_arr_t(0 to 4);                   -- the random quadwords of upload B
    variable bv     : std_logic_vector(63 downto 0);
    variable wi, nbx : natural;
    variable fcnt0, ovl0 : natural;
    variable gw     : std_logic_vector(31 downto 0);
    variable gn     : natural;
    type int_arr_t is array (natural range <>) of integer;
    type int_ptr_t is access int_arr_t;
    variable refm   : int_ptr_t;
    variable ra20   : std_logic_vector(19 downto 0);
    variable rd32   : std_logic_vector(31 downto 0);
    variable nbadm  : natural;
    variable stream : qw_ptr_t;
    variable nbad7  : natural;
    variable w7     : std_logic_vector(31 downto 0);
    variable tex0v  : std_logic_vector(63 downto 0);
    variable cld4_b : boolean;
    variable nbad10 : natural;

    procedure tick(n : natural := 1) is
    begin
      for i in 1 to n loop
        wait until rising_edge(clk);
        clocks := clocks + 1;
        assert clocks < MAX_CLOCKS report "FAIL time limit" severity failure;
      end loop;
    end procedure;

    procedure say(msg : string) is
      variable ml : line;
    begin
      write(ml, msg);
      writeline(output, ml);
    end procedure;

    procedure chk(c : boolean; msg : string) is
    begin
      nchk := nchk + 1;
      if not c then
        nerr := nerr + 1;
        if nerr <= 30 then say("ERROR: " & msg); end if;
      end if;
    end procedure;

    procedure bad(msg : string) is
    begin
      nerr := nerr + 1;
      if nerr <= 30 then say("ERROR: " & msg); end if;
    end procedure;

    impure function urand(n : natural) return natural is
    begin
      uniform(s1, s2, u);
      return natural(floor(u * real(n))) mod n;
    end function;

    -------------------------------------------------------------------------
    -- AXI4-Lite master
    -------------------------------------------------------------------------
    procedure wr(off : natural; dd : std_logic_vector(31 downto 0)) is
      variable aw_d, w_d : boolean := false;
      variable t : natural := 0;
    begin
      s_awaddr  <= std_logic_vector(to_unsigned(off, 12));
      s_wdata   <= dd;
      s_awvalid <= '1';
      s_wvalid  <= '1';
      loop
        tick;
        if not aw_d and s_awready = '1' then aw_d := true; s_awvalid <= '0'; end if;
        if not w_d and s_wready = '1' then w_d := true; s_wvalid <= '0'; end if;
        exit when aw_d and w_d;
        t := t + 1;
        assert t < 1000 report "FAIL AXI-Lite write timeout" severity failure;
      end loop;
      s_bready <= '1';
      t := 0;
      loop
        tick;
        exit when s_bvalid = '1';
        t := t + 1;
        assert t < 1000 report "FAIL AXI-Lite write response timeout" severity failure;
      end loop;
      chk(s_bresp = "00", "BRESP of a write is not OKAY");
      s_bready <= '0';
    end procedure;

    procedure wr64(off : natural; dd : std_logic_vector(63 downto 0)) is
    begin
      wr(off, dd(31 downto 0));
      wr(off + 4, dd(63 downto 32));
    end procedure;

    procedure rd(off : natural; dd : out std_logic_vector(31 downto 0)) is
      variable t : natural := 0;
    begin
      s_araddr  <= std_logic_vector(to_unsigned(off, 12));
      s_arvalid <= '1';
      loop
        tick;
        exit when s_arready = '1';
        t := t + 1;
        assert t < 1000 report "FAIL AXI-Lite read address timeout" severity failure;
      end loop;
      s_arvalid <= '0';
      s_rready  <= '1';
      t := 0;
      loop
        tick;
        exit when s_rvalid = '1';
        t := t + 1;
        assert t < 1000 report "FAIL AXI-Lite read data timeout" severity failure;
      end loop;
      dd := s_rdata;
      chk(s_rresp = "00", "RRESP of a read is not OKAY");
      s_rready <= '0';
    end procedure;

    procedure rd_eq(off : natural; e : std_logic_vector(31 downto 0); msg : string) is
      variable x : std_logic_vector(31 downto 0);
    begin
      rd(off, x);
      chk(x = e, msg & ": read " & to_hstring(x) & " expected " & to_hstring(e));
    end procedure;

    -------------------------------------------------------------------------
    -- driver functions (as gsfpga)
    -------------------------------------------------------------------------
    -- start the ring: the base address, the size, the write pointer 0, ENABLE
    procedure gif_setup is
    begin
      wr(C_OFF_GIF_BASE, std_logic_vector(GIF_BASE_ADDR));
      wr(C_OFF_GIF_SIZE, std_logic_vector(to_unsigned(RING_QW * 16, 32)));
      wr(C_OFF_GIF_WR_PTR, x"00000000");
      wr(C_OFF_GIF_CTRL, x"00000001");
      wp := 0;
    end procedure;

    -- software writer: nn quadwords of the array q from the index first. It reads GIF_RD_PTR, keeps one
    -- quadword free, writes a chunk into the ring, then moves GIF_WR_PTR.
    procedure gif_send(variable q : qw_ptr_t; first : natural; nn : natural) is
      variable sent  : natural := 0;
      variable rp, free, chunk : natural;
      variable x     : std_logic_vector(31 downto 0);
      variable guard : natural := 0;
    begin
      while sent < nn loop
        rd(C_OFF_GIF_RD_PTR, x);
        rp := to_integer(unsigned(x)) / 16;
        free := (rp + rq - wp - 1) mod rq;
        chunk := 1 + urand(CHUNK_MAX);
        if chunk > free then chunk := free; end if;
        if chunk > nn - sent then chunk := nn - sent; end if;
        if chunk > 0 then
          for i in 0 to chunk - 1 loop
            gifm.setq((wp + i) mod rq, q(first + sent + i));
          end loop;
          wp := (wp + chunk) mod rq;
          wr(C_OFF_GIF_WR_PTR, std_logic_vector(to_unsigned(wp * 16, 32)));
          sent := sent + chunk;
        end if;
        tick(urand(30));
        guard := guard + 1;
        assert guard < 10000000 report "FAIL GIF driver does not move" severity failure;
      end loop;
    end procedure;

    -- poll GIF_STATUS until the idle bit is 1, no error. A poll every few clocks.
    procedure wait_gif_idle is
      variable x : std_logic_vector(31 downto 0);
    begin
      loop
        rd(C_OFF_GIF_STATUS, x);
        chk(x(1) = '0', "GIF_STATUS error bit");
        exit when x(0) = '1';
        tick(20);
      end loop;
    end procedure;

    -- wait until the GS memory has no request and no AXI transfer, and the frame buffer slave is quiet
    procedure wait_quiet is
      variable n : natural := 0;
    begin
      loop
        tick;
        if mem_idle = '1' and fb_open = 0 then n := n + 1; else n := 0; end if;
        exit when n >= 8;
      end loop;
    end procedure;

    -- flush by register: MEM_CTRL, poll MEM_STATUS, W1C of FLUSH_DONE
    procedure flush_by_register is
      variable x : std_logic_vector(31 downto 0);
      variable t : natural := 0;
    begin
      wr(C_OFF_MEM_CTRL, x"00000001");
      loop
        rd(C_OFF_MEM_STATUS, x);
        exit when x(2) = '1';
        t := t + 1;
        assert t < 100000 report "FAIL no flush done in MEM_STATUS" severity failure;
        tick(10);
      end loop;
      chk(x(0) = '0', "FLUSH_BUSY is still 1 at FLUSH_DONE");
      chk(x(1) = '0', "MEM_STATUS error bit");
      wr(C_OFF_MEM_STATUS, x"00000004");
      rd(C_OFF_MEM_STATUS, x);
      chk(x(2) = '0', "FLUSH_DONE is not cleared by W1C");
    end procedure;

    -- CORE_STATUS: flags, idle, present
    procedure check_core_status(flags_exp : natural; msg : string) is
      variable x : std_logic_vector(31 downto 0);
    begin
      rd(C_OFF_CORE_STATUS, x);
      chk(x(31) = '1', msg & ": CORE_STATUS PRESENT is 0");
      chk(x(30 downto 17) = "00000000000000", msg & ": CORE_STATUS reserved bits " & to_hstring(x));
      chk(to_integer(unsigned(x(15 downto 0))) = flags_exp,
          msg & ": CORE_STATUS flags " & to_hstring(x(15 downto 0)) & " expected " &
          to_hstring(to_unsigned(flags_exp, 16)));
    end procedure;

    -- write the picture of the frame buffer: PPM header and pixels, row by row
    procedure put_str(s : string) is
    begin
      for i in s'range loop write(ppm, s(i)); end loop;
    end procedure;
    procedure put_byte(b : natural) is
    begin
      write(ppm, character'val(b));
    end procedure;

    -- compare with the reference PPM (the live picture) and write the PPM
    procedure compare_picture(front_buf : natural; w : natural; h : natural) is
      file rf   : char_file_t;
      variable st : file_open_status;
      variable c  : character;
      variable rw, rh, maxv, num : natural;
      variable offx, offy : natural;
      variable widx : natural;
      variable g : std_logic_vector(31 downto 0);
      variable er, eg, eb : natural;
      variable nbad : natural := 0;
      variable done_h : boolean;
      variable r_ok : boolean := false;
      variable st2 : file_open_status;

      procedure rch(variable ch : out character) is
      begin
        read(rf, ch);
      end procedure;
      -- read a number from the header (skips blanks and line ends)
      procedure rnum(variable n : out natural) is
        variable ch : character;
        variable acc : natural := 0;
      begin
        rch(ch);
        while ch = ' ' or ch = LF loop rch(ch); end loop;
        while ch >= '0' and ch <= '9' loop
          acc := acc * 10 + (character'pos(ch) - character'pos('0'));
          rch(ch);
        end loop;
        n := acc;
      end procedure;
    begin
      if w < FB_W then offx := ((FB_W - w) / 2 / 4) * 4; else offx := 0; end if;
      if h < FB_H then offy := (FB_H - h) / 2; else offy := 0; end if;
      chk(w <= FB_W and h <= FB_H, "picture " & integer'image(w) & "x" & integer'image(h) & " is larger than the frame buffer");
      if PPMOUT'length > 0 then
        file_open(st2, ppm, PPMOUT, write_mode);
        assert st2 = open_ok report "FAIL cannot write " & PPMOUT severity failure;
        put_str("P6" & LF & integer'image(w) & " " & integer'image(h) & LF & "255" & LF);
      end if;
      if REFPPM'length > 0 then
        file_open(st, rf, REFPPM, read_mode);
        assert st = open_ok report "FAIL cannot read " & REFPPM severity failure;
        rch(c); chk(c = 'P', "reference PPM: no P6");
        rch(c); chk(c = '6', "reference PPM: no P6");
        rnum(rw); rnum(rh); rnum(maxv);
        chk(rw = w and rh = h, "picture size " & integer'image(w) & "x" & integer'image(h) &
            " reference " & integer'image(rw) & "x" & integer'image(rh));
        chk(maxv = 255, "reference PPM: maximum value");
        r_ok := rw = w and rh = h;
      end if;
      for y in 0 to h - 1 loop
        for x in 0 to w - 1 loop
          widx := front_buf * (BUF_BYTES / 4) + (offy + y) * (STRIDE_BYTES / 4) + offx + x;
          g := fbm.getw(widx);
          if PPMOUT'length > 0 then
            put_byte(to_integer(unsigned(g(23 downto 16))));
            put_byte(to_integer(unsigned(g(15 downto 8))));
            put_byte(to_integer(unsigned(g(7 downto 0))));
          end if;
          if REFPPM'length > 0 and r_ok then
            rch(c); er := character'pos(c);
            rch(c); eg := character'pos(c);
            rch(c); eb := character'pos(c);
            if g(31 downto 24) /= x"FF" or to_integer(unsigned(g(23 downto 16))) /= er
               or to_integer(unsigned(g(15 downto 8))) /= eg or to_integer(unsigned(g(7 downto 0))) /= eb then
              nbad := nbad + 1;
              if nbad <= 5 then
                bad("display pixel " & integer'image(x) & "," & integer'image(y) & " is " & to_hstring(g) &
                    " reference " & to_hstring(to_unsigned(er * 65536 + eg * 256 + eb, 24)));
              end if;
            end if;
          end if;
        end loop;
      end loop;
      if PPMOUT'length > 0 then file_close(ppm); end if;
      if REFPPM'length > 0 and r_ok then
        file_close(rf);
        nchk := nchk + w * h;
        if nbad > 5 then bad(integer'image(nbad) & " wrong display pixels in total"); end if;
        say("gs_top_core_tb: display compare " & integer'image(w) & "x" & integer'image(h) & ": " &
            integer'image(nbad) & " pixels differ");
      end if;
    end procedure;

    -- the events of the log: order, kind, data and mask
    procedure check_event(i : natural; k : natural; id : std_logic_vector(31 downto 0);
                          m : std_logic_vector(31 downto 0); msg : string) is
    begin
      if i >= evlog.n then
        bad(msg & ": event " & integer'image(i) & " is missing, the log has " & integer'image(evlog.n));
      else
        chk(evlog.kind(i) = k, msg & ": event " & integer'image(i) & " has kind " & integer'image(evlog.kind(i)) &
            " expected " & integer'image(k));
        if k /= 1 then
          chk(evlog.data(i) = id, msg & ": event " & integer'image(i) & " id " & to_hstring(evlog.data(i)) &
              " expected " & to_hstring(id));
          chk(evlog.mask(i) = m, msg & ": event " & integer'image(i) & " mask " & to_hstring(evlog.mask(i)) &
              " expected " & to_hstring(m));
        end if;
      end if;
    end procedure;

    -------------------------------------------------------------------------------
    -- hand-made packets (PACKED A+D). A packet is a tag and n quadwords. The tag is at the index first.
    -------------------------------------------------------------------------------
    procedure put(variable q : inout qw_ptr_t; idx : inout natural; qv : std_logic_vector(127 downto 0)) is
    begin
      q(idx) := qv;
      idx := idx + 1;
    end procedure;

    function xyz(xp : natural; yp : natural) return std_logic_vector is
    begin
      return x"00000000" & std_logic_vector(to_unsigned(yp * 16, 16)) & std_logic_vector(to_unsigned(xp * 16, 16));
    end function;

    -- start of a packet with the setup of context 1 and a sprite of side x side pixels at (xo, yo), PSMCT32
    procedure sprite_pkt(variable q : inout qw_ptr_t; idx : inout natural; xo : natural; yo : natural; side : natural) is
    begin
      idx := idx + 1;                                                      -- the tag, see end_pkt
      put(q, idx, ad(16#4C#, x"00000000" & x"000A0000"));                  -- FRAME_1: FBP 0, FBW 10, PSMCT32
      put(q, idx, ad(16#4E#, x"00000001" & x"00000000"));                  -- ZBUF_1: ZMSK = 1
      put(q, idx, ad(16#40#, x"01DF0000" & x"027F0000"));                  -- SCISSOR_1: 0..639, 0..479
      put(q, idx, ad(16#47#, x"00000000" & x"00030000"));                  -- TEST_1: ZTE = 1, ZTST ALWAYS (no other test)
      put(q, idx, ad(16#18#, x"00000000" & x"00000000"));                  -- XYOFFSET_1: 0
      put(q, idx, ad(16#22#, x"00000000" & x"00000000"));                  -- SCANMSK: 0 (the stream before can set it)
      put(q, idx, ad(16#00#, x"00000000" & x"00000006"));                  -- PRIM: SPRITE
      put(q, idx, ad(16#01#, x"3F800000" & x"80402010"));                  -- RGBAQ
      put(q, idx, ad(16#05#, xyz(xo, yo)));                                -- XYZ2, vertex 0
      put(q, idx, ad(16#05#, xyz(xo + side, yo + side)));                  -- XYZ2, vertex 1: the sprite is drawn
    end procedure;

    -- the tag of the packet that starts at the index first, with the A+D quadwords up to idx
    procedure end_pkt(variable q : inout qw_ptr_t; first : natural; idx : natural) is
    begin
      q(first) := ad_tag(idx - first - 1);
    end procedure;

    -- Scan of the GIF packets of the stream: the expected events (writes of SIGNAL 0x60, FINISH 0x61 and LABEL
    -- 0x62 through PACKED A+D). It walks the tags itself. It does not use gif_unpack.
    procedure scan_events(variable q : inout qw_ptr_t; n : natural) is
      variable i : natural := 0;
      variable tq, dq : std_logic_vector(127 downto 0);
      variable nloop, nreg, cnt : natural;
      variable desc : std_logic_vector(3 downto 0);
      variable ra : natural;
    begin
      exlog.clear;
      i := 0;
      while i < n loop
        tq := q(i);
        i := i + 1;
        nloop := to_integer(unsigned(tq(14 downto 0)));
        nreg  := to_integer(unsigned(tq(63 downto 60)));
        if nreg = 0 then nreg := 16; end if;
        case tq(59 downto 58) is
          when "00" =>
            for lp in 0 to nloop - 1 loop
              for rg in 0 to nreg - 1 loop
                desc := tq(64 + 4 * rg + 3 downto 64 + 4 * rg);
                if i < n then
                  dq := q(i);
                  if desc = x"E" then
                    ra := to_integer(unsigned(dq(71 downto 64)));
                    if ra = 16#60# then exlog.add(0, dq(31 downto 0), dq(63 downto 32), 0, 0); end if;
                    if ra = 16#61# then exlog.add(1, x"00000000", x"00000000", 0, 0); end if;
                    if ra = 16#62# then exlog.add(2, dq(31 downto 0), dq(63 downto 32), 0, 0); end if;
                  end if;
                end if;
                i := i + 1;
              end loop;
            end loop;
          when "01" =>
            cnt := nloop * nreg;
            i := i + (cnt + 1) / 2;
          when others =>
            i := i + nloop;
        end case;
      end loop;
      assert i = n report "FAIL scan_events: the stream ends inside a packet (" & integer'image(i) & " of " &
                          integer'image(n) & ")" severity failure;
    end procedure;

    -- the expected SIGID and LBLID (the rule of gs_regs and of the CPU GS)
    variable sigid_exp, lblid_exp : std_logic_vector(31 downto 0) := (others => '0');

    procedure model_signal(id : std_logic_vector(31 downto 0); m : std_logic_vector(31 downto 0)) is
    begin
      sigid_exp := (sigid_exp and not m) or (id and m);
    end procedure;

    procedure model_label(id : std_logic_vector(31 downto 0); m : std_logic_vector(31 downto 0)) is
    begin
      lblid_exp := (lblid_exp and not m) or (id and m);
    end procedure;

    procedure check_siglblid(msg : string) is
    begin
      rd_eq(C_OFF_SIGLBLID, sigid_exp, msg & ": SIGID");
      rd_eq(C_OFF_SIGLBLID + 4, lblid_exp, msg & ": LBLID");
    end procedure;

    -------------------------------------------------------------------------------
    -- E7, E8, E9: helpers
    -------------------------------------------------------------------------------
    -- the word of a pixel in the DDR model (after a flush): format psm, base block bp, buffer width bw
    procedure ddr_pixel(xp : natural; yp : natural; psm : std_logic_vector(5 downto 0); bp : natural; bw : natural;
                        variable w : out std_logic_vector(31 downto 0)) is
    begin
      ra_x <= std_logic_vector(to_unsigned(xp, 11));
      ra_y <= std_logic_vector(to_unsigned(yp, 11));
      ra_bp <= std_logic_vector(to_unsigned(bp, 14));
      ra_bw <= std_logic_vector(to_unsigned(bw, 6));
      ra_psm <= psm;
      ra_valid <= '1';
      tick;
      ra_valid <= '0';
      tick;
      w := axi_mem.get(to_integer(unsigned(ra_addr(21 downto 2))));
    end procedure;

    -- CLUT A and CLUT B (16 entries each, all different)
    function clut_a(i : natural) return std_logic_vector is
    begin
      return x"80" & std_logic_vector(to_unsigned((i * 17) mod 256, 8)) & std_logic_vector(to_unsigned(255 - i * 17, 8)) &
             std_logic_vector(to_unsigned(i * 16 + 3, 8));
    end function;
    function clut_b(i : natural) return std_logic_vector is
    begin
      return x"40" & std_logic_vector(to_unsigned(i * 13 + 7, 8)) & std_logic_vector(to_unsigned(i * 5 + 1, 8)) &
             std_logic_vector(to_unsigned(200 - i * 9, 8));
    end function;

    -- BITBLTBUF for a transfer to block dbp, width dbw, format dpsm
    function bitbltbuf(dbp : natural; dbw : natural; dpsm : std_logic_vector(5 downto 0)) return std_logic_vector is
      variable b : std_logic_vector(63 downto 0) := (others => '0');
    begin
      b(61 downto 56) := dpsm;
      b(53 downto 48) := std_logic_vector(to_unsigned(dbw, 6));
      b(45 downto 32) := std_logic_vector(to_unsigned(dbp, 14));
      return b;
    end function;

    -- IMAGE upload of a CLUT of 16 PSMCT32 entries (CSM1: 8 x 2 pixels, buffer width 1) to block cbp. b_sel: CLUT B.
    procedure clut_upload(variable q : inout qw_ptr_t; idx : inout natural; cbp : natural; b_sel : boolean) is
      variable dq : std_logic_vector(127 downto 0);
    begin
      put(q, idx, ad_tag(4));
      put(q, idx, ad(16#50#, bitbltbuf(cbp, 1, "000000")));
      put(q, idx, ad(16#51#, x"0000000000000000"));                                   -- TRXPOS: (0, 0)
      put(q, idx, ad(16#52#, x"00000002" & x"00000008"));                             -- TRXREG: 8 x 2
      put(q, idx, ad(16#53#, x"0000000000000000"));                                   -- TRXDIR 0
      put(q, idx, img_tag(4));
      for k in 0 to 3 loop
        for j in 0 to 3 loop
          if b_sel then dq(32 * j + 31 downto 32 * j) := clut_b(4 * k + j);
          else dq(32 * j + 31 downto 32 * j) := clut_a(4 * k + j); end if;
        end loop;
        put(q, idx, dq);
      end loop;
    end procedure;

    -- TEX0: PSMT4 texture at block tbp (TBW 1, 16 x 2), DECAL, TCC 1, CLUT PSMCT32 at block cbp (CSM1, CSA 0)
    function tex0_t4(tbp : natural; cbp : natural; cld : natural) return std_logic_vector is
      variable t : std_logic_vector(63 downto 0) := (others => '0');
    begin
      t(13 downto 0)  := std_logic_vector(to_unsigned(tbp, 14));
      t(19 downto 14) := std_logic_vector(to_unsigned(1, 6));      -- TBW 1
      t(25 downto 20) := "010100";                                 -- PSM PSMT4
      t(29 downto 26) := x"4";                                     -- TW: 16
      t(33 downto 30) := x"1";                                     -- TH: 2
      t(34)           := '1';                                      -- TCC: RGBA
      t(36 downto 35) := "01";                                     -- TFX: DECAL
      t(50 downto 37) := std_logic_vector(to_unsigned(cbp, 14));
      t(54 downto 51) := "0000";                                   -- CPSM PSMCT32
      t(55)           := '0';                                      -- CSM1
      t(60 downto 56) := "00000";                                  -- CSA 0
      t(63 downto 61) := std_logic_vector(to_unsigned(cld, 3));
      return t;
    end function;

    -- one packet: the setup of context 1, TEX0 (value t0), a textured sprite of 16 x 2 pixels at (xo, yo), UV 0 to (16, 2)
    procedure tex_sprite_pkt(variable q : inout qw_ptr_t; idx : inout natural; xo : natural; yo : natural;
                             t0 : std_logic_vector(63 downto 0)) is
      variable first : natural;
    begin
      first := idx;
      idx := idx + 1;
      put(q, idx, ad(16#4C#, x"00000000" & x"000A0000"));                  -- FRAME_1: FBP 0, FBW 10, PSMCT32
      put(q, idx, ad(16#4E#, x"00000001" & x"00000000"));                  -- ZBUF_1: ZMSK = 1
      put(q, idx, ad(16#40#, x"01DF0000" & x"027F0000"));                  -- SCISSOR_1: 0..639, 0..479
      put(q, idx, ad(16#47#, x"00000000" & x"00030000"));                  -- TEST_1: ZTE = 1, ZTST ALWAYS
      put(q, idx, ad(16#18#, x"00000000" & x"00000000"));                  -- XYOFFSET_1: 0
      put(q, idx, ad(16#22#, x"00000000" & x"00000000"));                  -- SCANMSK: 0
      put(q, idx, ad(16#14#, x"00000000" & x"00000000"));                  -- TEX1_1: nearest
      put(q, idx, ad(16#08#, x"00000000" & x"00000000"));                  -- CLAMP_1: REPEAT
      put(q, idx, ad(16#1A#, x"00000000" & x"00000001"));                  -- PRMODECONT: AC = 1 (0 after a reset)
      put(q, idx, ad(16#06#, t0));                                         -- TEX0_1 (CLUT load by CLD)
      put(q, idx, ad(16#00#, x"00000000" & x"00000116"));                  -- PRIM: SPRITE, TME, FST
      put(q, idx, ad(16#01#, x"3F800000" & x"80808080"));                  -- RGBAQ
      put(q, idx, ad(16#03#, x"0000000000000000"));                        -- UV (0, 0)
      put(q, idx, ad(16#05#, xyz(xo, yo)));                                -- XYZ2, vertex 0
      put(q, idx, ad(16#03#, x"00000000" & x"00200100"));                  -- UV (16.0, 2.0)
      put(q, idx, ad(16#05#, xyz(xo + 16, yo + 2)));                       -- XYZ2, vertex 1: the sprite is drawn
      q(first) := ad_tag(idx - first - 1);
    end procedure;

    -- send a stream, wait for GIF idle and for the memory, flush
    procedure send_flush(variable q : inout qw_ptr_t; n : natural) is
    begin
      gif_send(q, 0, n);
      wait_gif_idle;
      wait_quiet;
      flush_by_register;
      wait_quiet;
    end procedure;

    -- count the pixels of the textured sprite at (xo, yo) that differ from CLUT A (b_sel false) or CLUT B
    procedure tex_sprite_check(xo : natural; yo : natural; b_sel : boolean; variable nb : out natural) is
      variable w, e : std_logic_vector(31 downto 0);
      variable n : natural := 0;
    begin
      for yy in 0 to 1 loop
        for xx in 0 to 15 loop
          ddr_pixel(xo + xx, yo + yy, "000000", 0, 10, w);
          if b_sel then e := clut_b(xx); else e := clut_a(xx); end if;
          if w /= e then n := n + 1; end if;
        end loop;
      end loop;
      nb := n;
    end procedure;

  begin
    -- 20 clocks: the pipeline of gs_pixel needs more than 7 clocks to leave its start state in a simulation
    rst <= '1';
    tick(20);
    rst <= '0';
    tick(5);

    ---------------------------------------------------------------------------
    -- DDR model: all words 0 (the memory of the CPU GS starts at 0)
    ---------------------------------------------------------------------------
    for i in 0 to MEM_WORDS - 1 loop
      axi_mem.set(i, x"00000000");
      axi_mem.rset(i, x"00000000");
    end loop;

    ---------------------------------------------------------------------------
    -- registers at the start
    ---------------------------------------------------------------------------
    rd_eq(C_OFF_ID, x"47530001", "ID");
    rd_eq(C_OFF_CORE_STATUS, x"80010000", "CORE_STATUS after the reset (PRESENT, IDLE, no flags)");
    rd_eq(C_OFF_GIF_STATUS, x"00000001", "GIF_STATUS idle with the ring not started");
    chk(gif_valid = '0', "o_gif_valid before the ring starts");

    ---------------------------------------------------------------------------
    -- phase 1: the stimulus file
    ---------------------------------------------------------------------------
    file_open(fstat, f, STIM, read_mode);
    assert fstat = open_ok report "FAIL cannot open " & STIM severity failure;
    while not endfile(f) loop
      readline(f, l);
      next when l'length = 0;
      read(l, tag);
      if tag = 'G' then nq := nq + 1; end if;
    end loop;
    file_close(f);
    assert nq > 0 report "FAIL no GIF quadword in " & STIM severity failure;
    gq := new qw_arr_t(0 to nq - 1);
    nq := 0;
    file_open(fstat, f, STIM, read_mode);
    while not endfile(f) loop
      readline(f, l);
      next when l'length = 0;
      read(l, tag);
      case tag is
        when 'G' =>
          read(l, path);
          hread(l, data);
          chk(path = 3 or (VU1_EN and path = 1), "the dump has a GIF path other than PATH3 (PATH1: only the VU1 commands with VU1_EN)");
          gq(nq) := data;
          nq := nq + 1;
          -- VU1 commands before a reset are allowed: a reset does not change the memories of VU1
          if path = 3 then seen_g := true; end if;
        when 'X' =>
          n_x := n_x + 1;
          chk(not seen_g, "GIF reset after the first quadword (not supported by the ring)");
        when 'Z' =>
          n_z := n_z + 1;
          chk(not seen_g, "GS reset after the first quadword (not supported)");
        when 'R' =>
          n_r := n_r + 1;
          bad("read of GS memory in the stimulus (not supported)");
        when 'V' =>
          pos := l.all'low;
          next_hex(l.all, pos, v);                                        -- frame
          next_hex(l.all, pos, v); pmode  := std_logic_vector(v);
          next_hex(l.all, pos, v); smode2 := std_logic_vector(v);
          next_hex(l.all, pos, v); fb1    := std_logic_vector(v);
          next_hex(l.all, pos, v); fb2    := std_logic_vector(v);
          next_hex(l.all, pos, v); d1     := std_logic_vector(v);
          next_hex(l.all, pos, v); d2     := std_logic_vector(v);
          next_hex(l.all, pos, v); crt_mode := to_integer(v(15 downto 0));
          next_hex(l.all, pos, v); v_pal  := to_integer(v(15 downto 0));
          vline_found := true;
        when others =>
          bad("unknown line in the stimulus: " & tag);
      end case;
    end loop;
    file_close(f);
    assert vline_found report "FAIL no V line in " & STIM severity failure;
    say("gs_top_core_tb: " & integer'image(nq) & " GIF quadwords, ring " & integer'image(RING_QW) & " quadwords");

    -- the video mode: tv = 1 for the modes 0, 2 and 3 of SetGsCrt
    if crt_mode = 0 or crt_mode = 2 or crt_mode = 3 then e_tv := '1'; else e_tv := '0'; end if;
    if v_pal /= 0 then e_pal := '1'; else e_pal := '0'; end if;

    -- the GS reset of the dump start: CSR RESET through the register (pulse o_gs_reset, reset of the core)
    if n_z > 0 then
      wr64(C_OFF_CSR, x"0000000000000200");
      tick(10);
      check_core_status(0, "after the CSR reset at the start");
    end if;

    -- measurement only: one host read in each page 0 to WARM_PAGES - 1 (with MEM_ONCHIP, these pages are on chip
    -- at the stream start, as in the steady state of a game). The reads do not change the memory.
    if WARM_PAGES > 0 then
      t0 := clocks;
      for pg in 0 to WARM_PAGES - 1 loop
        h_addr  <= std_logic_vector(to_unsigned(pg * 2048, 20));
        h_valid <= '1';
        loop
          tick;
          exit when host_ready = '1';
        end loop;
        h_valid <= '0';
      end loop;
      wait_quiet;
      say("gs_top_core_tb: warm start, " & integer'image(WARM_PAGES) & " pages read in " &
          integer'image(clocks - t0) & " clocks");
    end if;

    -- the software starts the ring and sends all quadwords. With PERF_SKIP_QW > 0, the driver sends the first
    -- PERF_SKIP_QW quadwords, waits for GIF idle, and then starts the measurement of the memory wait.
    gif_setup;
    if PERF_SKIP_QW > 0 and PERF_SKIP_QW < nq then
      gif_send(gq, 0, PERF_SKIP_QW);
      wait_gif_idle;
      say("gs_top_core_tb: first " & integer'image(PERF_SKIP_QW) & " quadwords done in " & integer'image(clocks) &
          " clocks, the measurement starts");
    end if;
    for k in 0 to 15 loop
      rd(16#080# + 4 * k, pcx);
      pc0(k) := unsigned(pcx);
    end loop;
    t0 := clocks;
    pf0 := (pf_rd_blk, pf_wr_blk, pf_out, pf_m_stall, rd_n);
    pf_miss0 := to_integer(unsigned(cnt_miss));
    if PERF_SKIP_QW > 0 and PERF_SKIP_QW < nq then
      gif_send(gq, PERF_SKIP_QW, nq - PERF_SKIP_QW);
    else
      gif_send(gq, 0, nq);
    end if;
    wait_gif_idle;
    -- the counters of gs_core (PERF_CORE, KNOWLEDGE K92 and K94) in the stream: differences
    write(pc_line, string'("gs_top_core_tb: core counters in the stream (PERF_CORE 0 to 15):"));
    for k in 0 to 15 loop
      rd(16#080# + 4 * k, pcx);
      write(pc_line, " " & integer'image(to_integer(unsigned(pcx) - pc0(k))));
    end loop;
    say(pc_line.all);
    deallocate(pc_line);
    say("gs_top_core_tb: stream done, " & integer'image(clocks - t0) & " clocks, core writes " &
        integer'image(wr_n) & ", core reads " & integer'image(rd_n));
    say("gs_top_core_tb: memory wait of the core in the stream: read port not taken " &
        integer'image(pf_rd_blk - pf0(0)) & " clocks, write port not taken " & integer'image(pf_wr_blk - pf0(1)) &
        " clocks, memory unit not ready " & integer'image(pf_m_stall - pf0(3)) & " clocks, open reads " &
        integer'image(pf_out - pf0(2)) & " read clocks (mean read latency " &
        integer'image((10 * (pf_out - pf0(2))) / maximum(1, rd_n - pf0(4)) / 10) & "." &
        integer'image((10 * (pf_out - pf0(2))) / maximum(1, rd_n - pf0(4)) mod 10) & " clocks), misses " &
        integer'image(to_integer(unsigned(cnt_miss)) - pf_miss0) & ", memory " & mem_kind);
    wait_quiet;
    -- the events of the stream: the same events in the same order as the scan of the packets
    scan_events(gq, nq);
    chk(evlog.n = exlog.n, "phase 1: " & integer'image(evlog.n) & " events, the stream has " & integer'image(exlog.n));
    for i in 0 to exlog.n - 1 loop
      if i < evlog.n then
        check_event(i, exlog.kind(i), exlog.data(i), exlog.mask(i), "phase 1");
      end if;
      if exlog.kind(i) = 0 then model_signal(exlog.data(i), exlog.mask(i)); end if;
      if exlog.kind(i) = 2 then model_label(exlog.data(i), exlog.mask(i)); end if;
    end loop;
    say("gs_top_core_tb: " & integer'image(exlog.n) & " SIGNAL, FINISH and LABEL events in the stream");
    if evlog.n > 0 then
      chk(idle_rise_clk >= evlog.tclk(evlog.n - 1), "phase 1: GIF idle rose before the last event");
      -- with VU1_EN the stream can end with programs of VU1 that draw after the last event
      chk(VU1_EN or evlog.tclk(evlog.n - 1) > wr_last_clk, "phase 1: the last event came before the last core write");
    end if;
    check_siglblid("phase 1");
    x1 := x"551B4000";
    for i in 0 to exlog.n - 1 loop
      if exlog.kind(i) = 0 then x1(0) := '1'; end if;
      if exlog.kind(i) = 1 then x1(1) := '1'; end if;
    end loop;
    rd_eq(C_OFF_CSR, x1, "phase 1: CSR events");
    wr(C_OFF_CSR, x"00000003");
    rd_eq(C_OFF_CSR, x"551B4000", "phase 1: CSR after W1C");
    -- all quadwords are taken, the ring is empty
    rd_eq(C_OFF_GIF_RD_PTR, std_logic_vector(to_unsigned(wp * 16, 32)), "GIF_RD_PTR = write pointer at the end");
    rd(C_OFF_GIF_STATUS, x1);
    chk(x1(0) = '1' and x1(1) = '0', "GIF_STATUS at the end " & to_hstring(x1));
    chk(gif_valid = '0', "o_gif_valid with an empty ring");
    chk(wr_n > 0, "the core wrote nothing");
    chk(rd_n = rsp_n, "reads " & integer'image(rd_n) & " responses " & integer'image(rsp_n));
    rd(C_OFF_CORE_STATUS, x1);
    chk(x1(31) = '1' and x1(16) = '1', "CORE_STATUS PRESENT and IDLE at the end " & to_hstring(x1));
    chk((x1(15 downto 0) and not std_logic_vector(to_unsigned(ALLOW_FLAGS, 16))) = x"0000",
        "flags of unsupported features: " & to_hstring(x1(15 downto 0)));
    if x1(15 downto 0) /= x"0000" then
      say("gs_top_core_tb: flags " & to_hstring(x1(15 downto 0)) & " are set, allowed by ALLOW_FLAGS " & integer'image(ALLOW_FLAGS));
    end if;

    -- the memory: flush, then write the DDR model as text
    flush_by_register;
    wait_quiet;
    file_open(fstat, f, MEMOUT, write_mode);
    assert fstat = open_ok report "FAIL cannot write " & MEMOUT severity failure;
    nzero := 0;
    deallocate(l);                                       -- l has the rest of the V line: the first line of the dump must be clean
    for i in 0 to MEM_WORDS - 1 loop
      w32 := axi_mem.get(i);
      if w32 /= x"00000000" then
        write(l, to_hstring(to_unsigned(i, 20)) & " " & to_hstring(w32));
        writeline(f, l);
        nzero := nzero + 1;
      end if;
    end loop;
    file_close(f);
    say("gs_top_core_tb: memory dump " & MEMOUT & ": " & integer'image(nzero) & " words that are not zero");
    chk(nzero > 0, "the DDR model has only zero words");
    if REFMEM'length > 0 then
      refm := new int_arr_t(0 to MEM_WORDS - 1);
      for i in 0 to MEM_WORDS - 1 loop refm(i) := 0; end loop;
      file_open(fstat, f, REFMEM, read_mode);
      assert fstat = open_ok report "FAIL cannot read " & REFMEM severity failure;
      while not endfile(f) loop
        readline(f, l);
        next when l'length = 0;
        hread(l, ra20);
        hread(l, rd32);
        refm(to_integer(unsigned(ra20))) := to_integer(signed(rd32));
      end loop;
      file_close(f);
      deallocate(l);
      nbadm := 0;
      for i in 0 to MEM_WORDS - 1 loop
        if axi_mem.get(i) /= std_logic_vector(to_signed(refm(i), 32)) then
          nbadm := nbadm + 1;
          if nbadm <= 5 then
            bad("memory word " & to_hstring(to_unsigned(i, 20)) & " is " & to_hstring(axi_mem.get(i)) &
                " reference " & to_hstring(std_logic_vector(to_signed(refm(i), 32))));
          end if;
        end if;
      end loop;
      nchk := nchk + MEM_WORDS;
      if nbadm > 5 then bad(integer'image(nbadm) & " wrong memory words in total"); end if;
      say("gs_top_core_tb: memory compare with " & REFMEM & ": " & integer'image(nbadm) & " words differ");
      deallocate(refm);
    end if;

    -- the display: the registers of the dump, then DISP_CTRL START
    wr(C_OFF_FB_BASE0, std_logic_vector(FB_ADDR0));
    wr(C_OFF_FB_BASE1, std_logic_vector(FB_ADDR1));
    wr64(C_OFF_PMODE, pmode);
    wr64(C_OFF_SMODE2, smode2);
    wr64(C_OFF_DISPFB1, fb1);
    wr64(C_OFF_DISPFB2, fb2);
    wr64(C_OFF_DISPLAY1, d1);
    wr64(C_OFF_DISPLAY2, d2);
    x1 := (others => '0'); x1(1) := e_tv; x1(2) := e_pal; x1(0) := '1';
    wr(C_OFF_DISP_CTRL, x1);
    -- wait for the frame
    t0 := 0;
    loop
      rd(C_OFF_FB_COUNT, x1);
      exit when x1(15 downto 0) /= x"0000" or x1(31 downto 16) /= x"0000";
      t0 := t0 + 1;
      assert t0 < 200000 report "FAIL no frame done" severity failure;
      tick(20);
    end loop;
    chk(x1(15 downto 0) = x"0001" and x1(31 downto 16) = x"0000", "FB_COUNT after the frame " & to_hstring(x1));
    loop
      rd(C_OFF_DISP_STATUS, x1);
      exit when x1(0) = '0';
      tick(20);
    end loop;
    rd(C_OFF_FB_STATUS, x1);
    if x1(1) = '1' then front := 1; else front := 0; end if;
    fw := to_integer(unsigned(pc_w_a));
    fh := to_integer(unsigned(pc_h_a));
    say("gs_top_core_tb: display picture " & integer'image(fw) & "x" & integer'image(fh) & ", front buffer " & integer'image(front));
    compare_picture(front, fw, fh);

    ---------------------------------------------------------------------------
    -- phase 2: events
    ---------------------------------------------------------------------------
    if EVENTS then
      -- E1: sprite of 64 x 64, LABEL, SIGNAL, FINISH
      stream := new qw_arr_t(0 to 63);
      nq := 0;
      sprite_pkt(stream, nq, 16, 16, 64);
      put(stream, nq, ad(16#62#, idm(x"00001234", x"0000FFFF")));        -- LABEL
      put(stream, nq, ad(16#60#, idm(x"AABB0001", x"FFFFFFFF")));        -- SIGNAL
      put(stream, nq, ad(16#61#, x"0000000000000000"));                  -- FINISH
      end_pkt(stream, 0, nq);
      model_label(x"00001234", x"0000FFFF");
      model_signal(x"AABB0001", x"FFFFFFFF");
      evlog.clear;
      wr0 := wr_n;
      gif_send(stream, 0, nq);
      -- poll CORE_STATUS and GIF_STATUS until GIF idle: IDLE of the core must be 0 while the core draws
      saw_busy := false;
      loop
        rd(C_OFF_CORE_STATUS, x1);
        if x1(16) = '0' then saw_busy := true; end if;
        rd(C_OFF_GIF_STATUS, x2);
        exit when x2(0) = '1';
        tick(5);
      end loop;
      chk(saw_busy, "E1: CORE_STATUS IDLE was 1 all the time while the core drew the sprite");
      tick(4);
      chk(evlog.n = 3, "E1: " & integer'image(evlog.n) & " events, expected 3");
      check_event(0, 2, x"00001234", x"0000FFFF", "E1");
      check_event(1, 0, x"AABB0001", x"FFFFFFFF", "E1");
      check_event(2, 1, x"00000000", x"00000000", "E1");
      if evlog.n >= 3 then
        for i in 0 to 2 loop
          chk(evlog.wcnt(i) - wr0 = 64 * 64, "E1: event " & integer'image(i) & " came after " &
              integer'image(evlog.wcnt(i) - wr0) & " of 4096 pixel writes");
          chk(evlog.tclk(i) > wr_last_clk, "E1: event " & integer'image(i) & " came before the last write");
          -- GIF idle must not come before the last event
        end loop;
        chk(idle_rise_clk >= evlog.tclk(2), "E1: GIF idle rose at clock " & integer'image(idle_rise_clk) &
            ", before the last event at " & integer'image(evlog.tclk(2)));
      end if;
      chk(wr_n - wr0 = 64 * 64, "E1: " & integer'image(wr_n - wr0) & " core writes, expected 4096");
      rd_eq(C_OFF_CSR, x"551B4003", "E1: CSR with SIGNAL and FINISH");
      check_siglblid("E1");
      wr(C_OFF_CSR, x"00000003");
      rd_eq(C_OFF_CSR, x"551B4000", "E1: CSR after W1C");
      check_core_status(0, "E1");

      -- E2: a sprite of 32 x 32 and 30 events of all kinds in one packet: the queue becomes full
      stream := new qw_arr_t(0 to 63);
      nq := 0;
      sprite_pkt(stream, nq, 200, 100, 32);
      for k in 0 to 29 loop
        case k mod 3 is
          when 0 =>
            put(stream, nq, ad(16#60#, idm(sig_id(k), sig_mask(k))));
          when 1 =>
            put(stream, nq, ad(16#62#, idm(lbl_id(k), lbl_mask(k))));
          when others =>
            put(stream, nq, ad(16#61#, x"0000000000000000"));
        end case;
      end loop;
      end_pkt(stream, 0, nq);
      evlog.clear;
      wr0 := wr_n;
      ev0 := hold_clk;
      gif_send(stream, 0, nq);
      wait_gif_idle;
      tick(4);
      chk(evlog.n = 30, "E2: " & integer'image(evlog.n) & " events, expected 30");
      for k in 0 to 29 loop
        case k mod 3 is
          when 0 =>
            check_event(k, 0, sig_id(k), sig_mask(k), "E2");
            model_signal(sig_id(k), sig_mask(k));
          when 1 =>
            check_event(k, 2, lbl_id(k), lbl_mask(k), "E2");
            model_label(lbl_id(k), lbl_mask(k));
          when others =>
            check_event(k, 1, x"00000000", x"00000000", "E2");
        end case;
      end loop;
      if evlog.n >= 1 then
        chk(evlog.wcnt(0) - wr0 = 32 * 32, "E2: the first event came after " & integer'image(evlog.wcnt(0) - wr0) &
            " of 1024 pixel writes");
      end if;
      chk(wr_n - wr0 = 32 * 32, "E2: " & integer'image(wr_n - wr0) & " core writes, expected 1024");
      chk(hold_clk > ev0, "E2: the stream did not stop (ev_hold stayed 0)");
      say("gs_top_core_tb: E2 hold clocks " & integer'image(hold_clk - ev0));
      check_siglblid("E2");
      rd_eq(C_OFF_CSR, x"551B4003", "E2: CSR with SIGNAL and FINISH");
      wr(C_OFF_CSR, x"00000003");
      rd_eq(C_OFF_CSR, x"551B4000", "E2: CSR after W1C");

      -- E3: TRXDIR with XDIR = 1 sets flag 7. CSR RESET clears the flags of the core.
      stream := new qw_arr_t(0 to 7);
      nq := 1;
      put(stream, nq, ad(16#53#, x"0000000000000001"));                 -- TRXDIR: local to host (not supported)
      end_pkt(stream, 0, nq);
      gif_send(stream, 0, nq);
      wait_gif_idle;
      check_core_status(16#80#, "E3 flag 7");
      wr64(C_OFF_CSR, x"0000000000000200");
      tick(10);
      check_core_status(0, "E3 after CSR RESET");
      rd_eq(C_OFF_CSR, x"551B4000", "E3: CSR after the reset");
      -- the events work again after the reset: a FINISH
      stream := new qw_arr_t(0 to 7);
      nq := 1;
      put(stream, nq, ad(16#61#, x"0000000000000000"));
      end_pkt(stream, 0, nq);
      evlog.clear;
      gif_send(stream, 0, nq);
      wait_gif_idle;
      tick(4);
      chk(evlog.n = 1, "E3: " & integer'image(evlog.n) & " events after the reset, expected 1");
      check_event(0, 1, x"00000000", x"00000000", "E3");
      rd_eq(C_OFF_CSR, x"551B4002", "E3: CSR with FINISH");
      wr(C_OFF_CSR, x"00000002");

      -- E4 needs an open packet. With VU1_EN, vu1_port is busy while a packet is open (reset only at the end of a packet)
      if not VU1_EN then
        -- E4: GS reset in the middle of a packet. P0 is a packet of 20 loops with one A+D quadword (LABEL). The ring
        -- is empty and the core is idle. CSR RESET must reset the GIF unpack state of the core and of gs_events.
        -- Then P1 and P2 must be read as packets. If the unpack state stayed, the quadword of P1 would be an A+D
        -- quadword with the address 0x61 (FINISH), and the quadword of P2 one with the address 0x53 (TRXDIR 1, flag 7).
        stream := new qw_arr_t(0 to 15);
        nq := 0;
        put(stream, nq, ad_tag(20));
        put(stream, nq, ad(16#62#, idm(x"0000ABCD", x"0000FFFF")));
        model_label(x"0000ABCD", x"0000FFFF");
        evlog.clear;
        gif_send(stream, 0, nq);
        wait_gif_idle;
        tick(4);
        chk(evlog.n = 1, "E4: " & integer'image(evlog.n) & " events before the reset, expected 1");
        check_event(0, 2, x"0000ABCD", x"0000FFFF", "E4");
        wr64(C_OFF_CSR, x"0000000000000200");
        tick(10);
        stream := new qw_arr_t(0 to 15);
        nq := 0;
        put(stream, nq, tag_regs(1, 16#61#));                              -- the tag as A+D quadword would be FINISH
        put(stream, nq, x"00000000000000000000000000000000");              -- RGBAQ payload
        put(stream, nq, tag_regs(1, 16#53#));                              -- the tag as A+D quadword would be TRXDIR 1
        put(stream, nq, x"00000000000000000000000000000000");              -- UV payload
        evlog.clear;
        gif_send(stream, 0, nq);
        wait_gif_idle;
        tick(8);
        chk(evlog.n = 0, "E4: " & integer'image(evlog.n) & " events after the reset, expected 0 (the unpack state was not reset)");
        check_core_status(0, "E4 (the unpack state of the core was not reset)");
        rd_eq(C_OFF_CSR, x"551B4000", "E4: CSR after the reset");
        -- and the normal packets work
        stream := new qw_arr_t(0 to 7);
        nq := 1;
        put(stream, nq, ad(16#60#, idm(x"00005A5A", x"0000FFFF")));
        model_signal(x"00005A5A", x"0000FFFF");
        end_pkt(stream, 0, nq);
        evlog.clear;
        gif_send(stream, 0, nq);
        wait_gif_idle;
        tick(4);
        chk(evlog.n = 1, "E4: " & integer'image(evlog.n) & " events after the reset, expected 1");
        check_event(0, 0, x"00005A5A", x"0000FFFF", "E4");
        check_siglblid("E4");
        wr(C_OFF_CSR, x"00000001");
      end if;

      -- E5: IMAGE upload to PSMT4. BITBLTBUF: DBP 64, DBW 2, DPSM PSMT4 (0x14). TRXDIR 0 (host to local).
      -- Upload A: 32 x 7 pixels of 0xF from (0, 0): 7 quadwords. Upload B: 21 x 7 random pixels from (5, 0): 5 quadwords.
      stream := new qw_arr_t(0 to 63);
      nq := 0;
      bv := (others => '0');
      bv(61 downto 56) := "010100"; bv(53 downto 48) := std_logic_vector(to_unsigned(2, 6));
      bv(45 downto 32) := std_logic_vector(to_unsigned(64, 14));
      put(stream, nq, ad_tag(4));
      put(stream, nq, ad(16#50#, bv));
      put(stream, nq, ad(16#51#, x"0000000000000000"));                                   -- TRXPOS: (0, 0)
      put(stream, nq, ad(16#52#, x"00000007" & x"00000020"));                             -- TRXREG: 32 x 7
      put(stream, nq, ad(16#53#, x"0000000000000000"));                                   -- TRXDIR 0
      put(stream, nq, img_tag(7));
      for k in 0 to 6 loop put(stream, nq, (others => '1')); end loop;
      put(stream, nq, ad_tag(4));
      put(stream, nq, ad(16#50#, bv));
      put(stream, nq, ad(16#51#, x"00000005" & x"00000000"));                             -- TRXPOS: DSAX 5, DSAY 0
      put(stream, nq, ad(16#52#, x"00000007" & x"00000015"));                             -- TRXREG: 21 x 7
      put(stream, nq, ad(16#53#, x"0000000000000000"));
      put(stream, nq, img_tag(5));
      for k in 0 to 4 loop
        for j in 0 to 3 loop
          bq(k)(32 * j + 31 downto 32 * j) := std_logic_vector(to_unsigned(urand(65536), 16)) &
                                              std_logic_vector(to_unsigned(urand(65536), 16));
        end loop;
        put(stream, nq, bq(k));
      end loop;
      -- expected pixels
      for y in 0 to 6 loop
        for x in 0 to 31 loop px4(x, y) := 15; end loop;
      end loop;
      for k in 0 to 21 * 7 - 1 loop
        px4(5 + (k mod 21), k / 21) := to_integer(unsigned(bq(k / 32)(4 * (k mod 32) + 3 downto 4 * (k mod 32))));
      end loop;
      gif_send(stream, 0, nq);
      wait_gif_idle;
      wait_quiet;
      flush_by_register;
      wait_quiet;
      nbx := 0;
      for y in 0 to 6 loop
        for x in 0 to 31 loop
          ra_x <= std_logic_vector(to_unsigned(x, 11));
          ra_y <= std_logic_vector(to_unsigned(y, 11));
          ra_bp <= std_logic_vector(to_unsigned(64, 14));
          ra_bw <= std_logic_vector(to_unsigned(2, 6));
          ra_psm <= "010100";
          ra_valid <= '1';
          tick;
          ra_valid <= '0';
          tick;
          wi := to_integer(unsigned(ra_addr(21 downto 2)));
          gw := axi_mem.get(wi);
          gn := to_integer(unsigned(gw(8 * to_integer(unsigned(ra_addr(1 downto 0))) + 7 downto 8 * to_integer(unsigned(ra_addr(1 downto 0))))));
          if ra_nib = '1' then gn := gn / 16; else gn := gn mod 16; end if;
          if gn /= px4(x, y) then
            nbx := nbx + 1;
            if nbx <= 5 then
              bad("E5: PSMT4 pixel " & integer'image(x) & "," & integer'image(y) & " is " & integer'image(gn) &
                  " expected " & integer'image(px4(x, y)));
            end if;
          end if;
        end loop;
      end loop;
      nchk := nchk + 32 * 7;
      if nbx > 5 then bad("E5: " & integer'image(nbx) & " wrong PSMT4 pixels in total"); end if;
      check_core_status(0, "E5");

      -- E6: a display frame and a sprite of 128 x 128 pixels (PSMCT32, FBP 0, FBW 10) at the same time
      rd(C_OFF_FB_COUNT, x1);
      fcnt0 := to_integer(unsigned(x1(15 downto 0)));
      x1 := (others => '0'); x1(1) := e_tv; x1(2) := e_pal; x1(0) := '1';
      wr(C_OFF_DISP_CTRL, x1);
      stream := new qw_arr_t(0 to 31);
      nq := 0;
      sprite_pkt(stream, nq, 100, 50, 128);
      end_pkt(stream, 0, nq);
      wr0 := wr_n;
      ovl0 := wr_ovl;
      gif_send(stream, 0, nq);
      wait_gif_idle;
      chk(wr_ovl - ovl0 >= 4096, "E6: only " & integer'image(wr_ovl - ovl0) & " core writes while gs_pcrtc was busy, expected 4096 or more");
      say("gs_top_core_tb: E6 core writes while gs_pcrtc is busy: " & integer'image(wr_ovl - ovl0) & " of 16384");
      t0 := 0;
      loop
        rd(C_OFF_FB_COUNT, x1);
        exit when to_integer(unsigned(x1(15 downto 0))) /= fcnt0 or x1(31 downto 16) /= x"0000";
        t0 := t0 + 1;
        assert t0 < 200000 report "FAIL E6: no frame done" severity failure;
        tick(20);
      end loop;
      chk(to_integer(unsigned(x1(15 downto 0))) = fcnt0 + 1 and x1(31 downto 16) = x"0000",
          "E6: FB_COUNT after the frame " & to_hstring(x1));
      loop
        rd(C_OFF_DISP_STATUS, x1);
        exit when x1(0) = '0';
        tick(20);
      end loop;
      chk(wr_n - wr0 = 128 * 128, "E6: " & integer'image(wr_n - wr0) & " core writes, expected 16384");
      flush_by_register;
      wait_quiet;
      nbx := 0;
      for k in 0 to 63 loop
        ra_x <= std_logic_vector(to_unsigned(100 + urand(128), 11));
        ra_y <= std_logic_vector(to_unsigned(50 + urand(128), 11));
        ra_bp <= std_logic_vector(to_unsigned(0, 14));
        ra_bw <= std_logic_vector(to_unsigned(10, 6));
        ra_psm <= "000000";
        ra_valid <= '1';
        tick;
        ra_valid <= '0';
        tick;
        gw := axi_mem.get(to_integer(unsigned(ra_addr(21 downto 2))));
        if gw /= x"80402010" then
          nbx := nbx + 1;
          if nbx <= 5 then bad("E6: sprite pixel word is " & to_hstring(gw) & " expected 80402010"); end if;
        end if;
      end loop;
      nchk := nchk + 64;
      if nbx > 5 then bad("E6: " & integer'image(nbx) & " wrong sprite pixels in total"); end if;
      check_core_status(0, "E6");

      -- E7: CLUT after CSR RESET. CLUT at block 0x3000, PSMT4 texture at block 0x3040 (outside the frame buffer).
      stream := new qw_arr_t(0 to 127);
      nq := 0;
      clut_upload(stream, nq, 16#3000#, false);                          -- CLUT A
      put(stream, nq, ad_tag(4));                                         -- texture: 16 x 2 PSMT4, texel x = index x
      put(stream, nq, ad(16#50#, bitbltbuf(16#3040#, 1, "010100")));
      put(stream, nq, ad(16#51#, x"0000000000000000"));
      put(stream, nq, ad(16#52#, x"00000002" & x"00000010"));
      put(stream, nq, ad(16#53#, x"0000000000000000"));
      put(stream, nq, img_tag(1));
      put(stream, nq, x"FEDCBA9876543210FEDCBA9876543210");
      tex_sprite_pkt(stream, nq, 300, 200, tex0_t4(16#3040#, 16#3000#, 2));   -- CLD 2: load, CBP0 = CBP
      send_flush(stream, nq);
      tex_sprite_check(300, 200, false, nbad7);
      chk(nbad7 = 0, "E7: " & integer'image(nbad7) & " of 32 pixels of the first sprite are not CLUT A (setup of the test)");
      ddr_pixel(305, 201, "000000", 0, 10, w7);
      say("gs_top_core_tb: E7 pixel (5, 1) of the first sprite " & to_hstring(w7) & ", CLUT A entry 5 " & to_hstring(clut_a(5)));
      -- CLUT B into the memory, then a sprite with CLD 0: the CLUT buffer keeps A
      stream := new qw_arr_t(0 to 127);
      nq := 0;
      clut_upload(stream, nq, 16#3000#, true);
      tex_sprite_pkt(stream, nq, 300, 204, tex0_t4(16#3040#, 16#3000#, 0));
      send_flush(stream, nq);
      tex_sprite_check(300, 204, false, nbad7);
      chk(nbad7 = 0, "E7: " & integer'image(nbad7) & " of 32 pixels of the sprite with CLD 0 before the reset are not CLUT A");
      -- CSR RESET, then a sprite with CLD 0 (all registers again, the reset cleared them)
      wr64(C_OFF_CSR, x"0000000000000200");
      tick(10);
      check_core_status(0, "E7 after CSR RESET");
      stream := new qw_arr_t(0 to 127);
      nq := 0;
      tex_sprite_pkt(stream, nq, 300, 208, tex0_t4(16#3040#, 16#3000#, 0));
      send_flush(stream, nq);
      tex_sprite_check(300, 208, false, nbad7);
      chk(nbad7 = 0, "E7: " & integer'image(nbad7) & " of 32 pixels of the sprite with CLD 0 after CSR RESET are not CLUT A " &
          "(the CPU GS keeps the CLUT buffer in soft_reset)");
      say("gs_top_core_tb: E7 CLUT after CSR RESET: " & integer'image(32 - nbad7) & " of 32 pixels have CLUT A (CPU GS: 32)");
      -- CLD 4 with the CBP of the CLD 2 load before the reset
      stream := new qw_arr_t(0 to 127);
      nq := 0;
      tex_sprite_pkt(stream, nq, 300, 212, tex0_t4(16#3040#, 16#3000#, 4));
      send_flush(stream, nq);
      tex_sprite_check(300, 212, true, nbad7);
      cld4_b := nbad7 = 0;
      tex_sprite_check(300, 212, false, nbad7);
      chk(not cld4_b and nbad7 = 0, "E7: the sprite with CLD 4 after CSR RESET is not CLUT A (" & integer'image(nbad7) &
          " of 32 pixels differ): gs_core must keep CBP0 and skip the load, as the CPU GS");
      check_core_status(0, "E7");

      -- E10: texture cache and host writes. A sprite with the texture of E7 (CLD 0, CLUT A) puts the lines of the
      -- texture into the texture cache of gs_core. The host port writes 0 to all 64 words of the texture block 0x3040.
      -- A second sprite with the same texture must show CLUT A entry 0 in all pixels (no old texel of the cache).
      stream := new qw_arr_t(0 to 127);
      nq := 0;
      tex_sprite_pkt(stream, nq, 300, 216, tex0_t4(16#3040#, 16#3000#, 0));
      send_flush(stream, nq);
      tex_sprite_check(300, 216, false, nbad10);
      chk(nbad10 = 0, "E10: " & integer'image(nbad10) & " of 32 pixels of the first sprite are not CLUT A (setup of the test)");
      for k in 0 to 63 loop
        h_addr  <= std_logic_vector(to_unsigned(16#3040# * 64 + k, 20));
        h_wdata <= x"00000000";
        h_we    <= '1';
        h_valid <= '1';
        loop
          tick;
          exit when host_ready = '1';
        end loop;
        h_valid <= '0';
        h_we    <= '0';
      end loop;
      wait_quiet;
      stream := new qw_arr_t(0 to 127);
      nq := 0;
      tex_sprite_pkt(stream, nq, 300, 220, tex0_t4(16#3040#, 16#3000#, 0));
      send_flush(stream, nq);
      nbad10 := 0;
      for yy in 0 to 1 loop
        for xx in 0 to 15 loop
          ddr_pixel(300 + xx, 220 + yy, "000000", 0, 10, w7);
          if w7 /= clut_a(0) then nbad10 := nbad10 + 1; end if;
        end loop;
      end loop;
      nchk := nchk + 32;
      chk(nbad10 = 0, "E10: " & integer'image(nbad10) & " of 32 pixels of the sprite after the host writes are not CLUT A " &
          "entry 0: the texture cache of gs_core has old texels");
      say("gs_top_core_tb: E10 texture after 64 host writes: " & integer'image(32 - nbad10) & " of 32 pixels are new");
      check_core_status(0, "E10");

      -- E8 needs an open packet. With VU1_EN, vu1_port is busy while a packet is open (reset only at the end of a packet)
      if not VU1_EN then
        -- E8: GIF unpack reset (GIF_CTRL = ENABLE + UNPACK_RESET). The drawing registers and vertex 0 must stay.
        stream := new qw_arr_t(0 to 31);
        nq := 1;
        put(stream, nq, ad(16#4C#, x"00000000" & x"000A0000"));            -- FRAME_1
        put(stream, nq, ad(16#4E#, x"00000001" & x"00000000"));            -- ZBUF_1: ZMSK
        put(stream, nq, ad(16#40#, x"01DF0000" & x"027F0000"));            -- SCISSOR_1
        put(stream, nq, ad(16#47#, x"00000000" & x"00030000"));            -- TEST_1
        put(stream, nq, ad(16#18#, x"00000000" & x"00000000"));            -- XYOFFSET_1
        put(stream, nq, ad(16#22#, x"00000000" & x"00000000"));            -- SCANMSK
        put(stream, nq, ad(16#00#, x"00000000" & x"00000006"));            -- PRIM: SPRITE
        put(stream, nq, ad(16#05#, xyz(400, 300)));                        -- XYZ2, vertex 0 (no kick)
        end_pkt(stream, 0, nq);
        put(stream, nq, ad_tag(20));                                        -- open packet: 20 loops, one quadword
        put(stream, nq, ad(16#62#, idm(x"00004321", x"0000FFFF")));        -- LABEL
        model_label(x"00004321", x"0000FFFF");
        evlog.clear;
        wr0 := wr_n;
        gif_send(stream, 0, nq);
        wait_gif_idle;
        tick(4);
        chk(evlog.n = 1, "E8: " & integer'image(evlog.n) & " events before the unpack reset, expected 1");
        chk(wr_n = wr0, "E8: the setup packet wrote pixels");
        wr(C_OFF_GIF_CTRL, x"00000003");                                    -- ENABLE stays 1, UNPACK_RESET pulse
        rd_eq(C_OFF_GIF_CTRL, x"00000001", "E8: GIF_CTRL after the unpack reset (ENABLE 1, the pulse bit reads 0)");
        tick(10);
        stream := new qw_arr_t(0 to 15);
        nq := 0;
        put(stream, nq, tag_regs(1, 16#61#));                              -- as A+D quadword: FINISH
        put(stream, nq, x"00000000000000000000000000000000");              -- RGBAQ payload
        put(stream, nq, tag_regs(1, 16#53#));                              -- as A+D quadword: TRXDIR 1
        put(stream, nq, x"00000000000000000000000000000000");              -- UV payload
        evlog.clear;
        gif_send(stream, 0, nq);
        wait_gif_idle;
        tick(8);
        chk(evlog.n = 0, "E8: " & integer'image(evlog.n) & " events after the unpack reset, expected 0 (gs_events did not reset its unpack state)");
        check_core_status(0, "E8 (the unpack state of the core was not reset)");
        rd_eq(C_OFF_CSR, x"551B4000", "E8: CSR after the unpack reset");
        check_siglblid("E8");
        -- vertex 1: the sprite of 8 x 8 pixels at (400, 300) needs FRAME, TEST, PRIM and vertex 0 of the setup packet
        stream := new qw_arr_t(0 to 7);
        nq := 1;
        put(stream, nq, ad(16#01#, x"3F800000" & x"5A3C2D1E"));            -- RGBAQ
        put(stream, nq, ad(16#05#, xyz(408, 308)));                        -- XYZ2, vertex 1
        end_pkt(stream, 0, nq);
        wr0 := wr_n;
        send_flush(stream, nq);
        chk(wr_n - wr0 = 64, "E8: " & integer'image(wr_n - wr0) & " core writes for the sprite, expected 64 " &
            "(the unpack reset changed the drawing registers or the vertex queue)");
        nbx := 0;
        for k in 0 to 63 loop
          ddr_pixel(400 + k mod 8, 300 + k / 8, "000000", 0, 10, gw);
          if gw /= x"5A3C2D1E" then nbx := nbx + 1; end if;
        end loop;
        nchk := nchk + 64;
        chk(nbx = 0, "E8: " & integer'image(nbx) & " of 64 sprite pixels are wrong after the unpack reset");
        check_core_status(0, "E8");
      end if;

      -- E9: memory clear. All words of the DDR model get a pattern after a flush. The clear must write 0 to all.
      flush_by_register;
      wait_quiet;
      for i in 0 to MEM_WORDS - 1 loop
        axi_mem.set(i, pattern(i, 7) or x"00000001");
      end loop;
      rd_eq(C_OFF_MEM_STATUS, x"00000000", "E9: MEM_STATUS before the clear");
      t0 := clocks;
      wr(C_OFF_MEM_CTRL, x"00000002");
      rd(C_OFF_MEM_STATUS, x1);
      chk(x1(3) = '1' and x1(4) = '0', "E9: MEM_STATUS after the start of the clear " & to_hstring(x1) & " (CLEAR_BUSY expected)");
      wr(C_OFF_MEM_CTRL, x"00000002");                                    -- a second start while busy has no effect
      gn := 0;
      loop
        rd(C_OFF_MEM_STATUS, x1);
        exit when x1(4) = '1';
        gn := gn + 1;
        assert gn < 1000000 report "FAIL E9: no CLEAR_DONE" severity failure;
        tick(200);
      end loop;
      say("gs_top_core_tb: E9 memory clear of " & integer'image(MEM_WORDS) & " words: about " & integer'image(clocks - t0) &
          " clocks (" & real'image(real(clocks - t0) / real(MEM_WORDS)) & " clocks for each word)");
      chk(x1(3) = '0', "E9: CLEAR_BUSY is 1 at CLEAR_DONE");
      chk(x1(1) = '0', "E9: MEM_STATUS error bit after the clear");
      tick(50);
      rd(C_OFF_MEM_STATUS, x1);
      chk(x1(3) = '0' and x1(4) = '1', "E9: MEM_STATUS 50 clocks after CLEAR_DONE " & to_hstring(x1) & " (no second clear)");
      wr(C_OFF_MEM_STATUS, x"00000010");
      rd_eq(C_OFF_MEM_STATUS, x"00000000", "E9: CLEAR_DONE after W1C");
      flush_by_register;
      wait_quiet;
      nbx := 0;
      for i in 0 to MEM_WORDS - 1 loop
        if axi_mem.get(i) /= x"00000000" then
          nbx := nbx + 1;
          if nbx <= 5 then bad("E9: DDR word " & to_hstring(to_unsigned(i, 20)) & " is " & to_hstring(axi_mem.get(i)) & " after the clear"); end if;
        end if;
      end loop;
      nchk := nchk + MEM_WORDS;
      if nbx > 5 then bad("E9: " & integer'image(nbx) & " DDR words are not 0 after the clear"); end if;
      say("gs_top_core_tb: E9 " & integer'image(nbx) & " DDR words are not 0 after the clear and the flush");
      -- the core draws after the clear
      stream := new qw_arr_t(0 to 31);
      nq := 0;
      sprite_pkt(stream, nq, 20, 20, 16);
      end_pkt(stream, 0, nq);
      wr0 := wr_n;
      send_flush(stream, nq);
      chk(wr_n - wr0 = 256, "E9: " & integer'image(wr_n - wr0) & " core writes for the sprite after the clear, expected 256");
      ddr_pixel(27, 27, "000000", 0, 10, gw);
      chk(gw = x"80402010", "E9: sprite pixel after the clear is " & to_hstring(gw));
      ddr_pixel(40, 27, "000000", 0, 10, gw);
      chk(gw = x"00000000", "E9: pixel outside the sprite after the clear is " & to_hstring(gw));
      check_core_status(0, "E9");
    end if;

    ---------------------------------------------------------------------------
    -- end: no error in the slaves and monitors
    ---------------------------------------------------------------------------
    rd(C_OFF_MEM_STATUS, x1);
    chk(x1(1) = '0', "MEM_STATUS error bit at the end");
    chk(gs_err = 0, "GIF slave has errors");
    chk(fb_err = 0, "frame buffer slave has errors");
    chk(mon_err = 0, "monitors found " & integer'image(mon_err) & " errors");
    say("gs_top_core_tb: core writes with a part of the word: " & integer'image(wr_part) & ", with a nibble mask: " & integer'image(wr_nib));
    say("gs_top_core_tb: read request changed while not ready: " & integer'image(rd_chg) & " times (the core mixes pixel and texel reads)");
    say("gs_top_core_tb: handshakes of the second core write port: " & integer'image(to_integer(<<signal u_dut.cl_w2_cnt : unsigned(31 downto 0)>>)));
    say("gs_top_core_tb: " & integer'image(clocks) & " clocks, core writes " & integer'image(wr_n) & ", core reads " &
        integer'image(rd_n) & ", cache accesses " & integer'image(to_integer(unsigned(cnt_access))) & ", misses " &
        integer'image(to_integer(unsigned(cnt_miss))) & ", GIF bursts " & integer'image(gs_bursts));
    say("gs_top_core_tb: " & integer'image(nchk) & " checks, " & integer'image(nerr) & " errors");
    if nerr = 0 then
      say("gs_top_core_tb: PASS");
    else
      say("gs_top_core_tb: FAIL");
      assert false report "FAIL gs_top_core_tb: errors" severity failure;
    end if;
    finish;
  end process main;

end architecture sim;
