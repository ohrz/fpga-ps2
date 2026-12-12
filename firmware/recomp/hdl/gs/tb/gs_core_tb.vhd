-------------------------------------------------------------------------------
-- Title      : Testbench of gs_core with the GIF stream of a GS dump (PLAN M5f)
-- File       : gs_core_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Reads the stimulus file (generic STIM, format in core_stimulus.cpp) and sends
-- the GIF quadwords to gs_core. The testbench sends a quadword when o_ready is '1'.
-- It applies the memory writes of gs_core to a memory model of 4 MiB (zero at the start).
-- The model also answers the read requests of gs_core (destination of the alpha blend, DATE,
-- and the old Z word of the Z test). The Z buffer is a part of the same memory.
-- Back pressure: MEM_READY 0 means i_mem_ready and i_rd_ready are always '1'. MEM_READY 1 means
-- pseudo-random sequences (75 percent '1' each). The read latency is RD_LAT clocks (1 or more)
-- if MEM_READY is 0. If MEM_READY is 1, it is RD_LAT plus a random value of 0 to 3 clocks.
-- The responses keep the order of the requests, one response in each clock.
-- A read sees all writes of the clocks before. The model reads before it writes in one clock.
-- At the V line, the testbench waits for o_idle, writes the memory as text (generic MEMOUT):
-- one line "<word address, 5 hex digits> <data, 8 hex digits>" for each word that is not
-- zero. The program core_picture.cpp makes the PPM picture from this file.
-- Checks: o_flags must be 0 (the generic ALLOW_FLAGS is a mask of flag bits that the test accepts,
-- the default is 0), no IMAGE quadword, no memory write without a byte enable,
-- no write outside of 4 MiB, no read of GS memory (a GS reset after the first quadword waits until o_idle is '1' and
-- sets the memory model to zero, as the fork runtime; the counters are then not compared),
-- and the simulation must end before MAX_CLOCKS.
-- MEMIN (optional, default ""): a memory file in the format of MEMOUT. The model loads it before the first clock.
-- Use it with a window of stimslice.py: the file is the memory at the start of the window.
-- REFMEM (optional, default ""): a memory file in the format of MEMOUT (core_random OUT.mem). The testbench compares
-- all 1 M words with it (a word that is not in the file must be zero). A difference is an error.
-- Performance counters of gs_core (o_perf): the testbench reads all 16 counters at the end and reports them.
-- Checks: accepted reads = reads of the memory model, accepted writes = writes of the memory model, texel items =
-- textured pixels, clocks with a stall = 0 if MEM_READY = 0, the wait clocks of the word scoreboard (counters 12
-- and 13) are not more than the clocks with the overlap rule (counter 2), the line fills of the texture cache
-- (counter 14) need 16 accepted reads each, the wait clocks of the texture cache (counter 15) are not more than
-- the busy clocks. OVL_PRIMS (optional, -1: no check) is the expected
-- number of textured primitives with the overlap rule (counter 4, the model of core_random). With OVL_RECT the
-- counter can be less than OVL_PRIMS, because the model does not know the shifted rectangle rule.
-- Report: quadwords, primitives, sprites, triangles, lines and points, skipped primitives, memory writes and reads,
-- words that are not zero, clocks (also clocks for each write), errors. The simulation stops with a
-- failure if there is an error.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use std.env.all;

entity gs_core_tb is
  generic (
    STIM       : string  := "core_stimulus.txt";
    MEMOUT     : string  := "core_memory.txt";
    MEM_READY  : natural := 0;
    RD_LAT     : natural := 2;
    ALLOW_FLAGS: natural := 0;
    MAX_CLOCKS : natural := 200000000;
    REFMEM     : string  := "";
    MEMIN      : string  := "";  -- memory at the start (format of MEMOUT), "" is all zero
    OVL_PRIMS  : integer := -1;
    TEX_COMPACT: boolean := false;  -- the compact bilinear filter in gs_core (generic TEX_COMPACT)
    LIN_FIXED  : boolean := false;  -- the fixed point bilinear filter in gs_core (references with PS2_GS_LIN_FIXED=8)
    SB_FAST    : boolean := false;  -- short release of the word scoreboard (generic SB_FAST)
    PIX_SHORT  : boolean := false;  -- gs_pixel with 5 clocks (generic PIX_SHORT)
    LIN_SHORT  : boolean := false;  -- short decode and TFX stages of the bilinear path (generic LIN_SHORT)
    LIN_FASTSUB: boolean := false;  -- integer path of the bilinear address unit (generic LIN_FASTSUB)
    LIN_DIRECT : boolean := false;  -- bilinear items go to the texture unit with their words (generic LIN_DIRECT)
    FAST_FP    : boolean := false;  -- FAST fp32 units in gs_core (generic FAST_FP)
    TRI_COV    : boolean := false;  -- gs_tri_cov in gs_core (generic TRI_COV)
    TRI_FIXED  : boolean := false;  -- gs_tri_dda in gs_core (generic TRI_FIXED)
    TEX_HUM    : boolean := false;  -- texture cache with hit under miss in gs_core (generic TEX_HUM)
    -- line port of the texture cache in gs_core (generic TEX_LINE). The model gives the 16 words of the clock of
    -- the request or (MEM_READY 1, random) of the clock of the response, and sometimes a miss (MEM_READY 1).
    TEX_LINE   : boolean := false;
    -- second write port of gs_core (generic DUAL_WR). The model takes its word together with the word of the write
    -- port in random clocks (MEM_READY 0: always), and never if the two words have the same address.
    DUAL_WR    : boolean := false;
    -- tile stage of gs_core (generic TILE). The model of the tile port takes a request in random clocks and
    -- sometimes gives a miss (MEM_READY 1). After a miss it waits for a word read on the read port.
    TILE       : boolean := false;
    TTILE      : boolean := false;
    SPR_FIXED  : boolean := false;  -- a SPRITE with texture through gs_tri_dda (references with PS2_GS_SPR_FIXED=1)
    PERF_CLASS : boolean := false;  -- the class counters of gs_core
    TT_NOTEX   : boolean := false;  -- a TRIANGLE without texture through the tile path of gs_ttile
    TT_NEAR    : boolean := false;  -- a primitive with texture and the nearest filter through the tile path of gs_ttile
    TT_LANES   : positive := 2;     -- number of texture lanes of gs_ttile (2 or 4)
    CHAIN      : boolean := false;  -- tile chain of gs_core (PLAN_PERFORMANCE S9a)
    TT_PIPE    : boolean := false;  -- setup pipe of the tile chain (PLAN_PERFORMANCE S9b)
    PROBE_T    : string  := "";     -- file of the probe T trace of gs_core (ttmodel.py), "" is no trace
    PROBE_P    : string  := "";     -- file of the probe P trace of gs_core (one line for each primitive), "" is no trace
    TL_LAT     : positive := 4;     -- clocks from a line request to its response (line port model, MEM_READY = 0)
    OVL_RECT   : boolean := false;  -- overlap rule of a SPRITE with its rectangle (KNOWLEDGE K161)
    TCOPY      : boolean := false;  -- copy mode of gs_tile for a SPRITE (KNOWLEDGE K256)
    TT_ZPRE    : boolean := false;  -- early Z test of the tile records in gs_ttile (KNOWLEDGE K263)
    TT_ZPART   : boolean := false;
    -- structure of the read request of gs_tile, the same decisions for 0 to 2 (M14-T1)
    TILE_RQ    : natural range 0 to 2 := 0;
    TEX_PREF   : boolean := false;  -- prefetch of the texture cache (KNOWLEDGE K172)
    TEX_LOOK   : natural := 0;      -- look ahead of the texture cache of the pixel path (G8)
    TT_SET_BITS : natural := 5;     -- 2 ** TT_SET_BITS sets in the cache of each texture lane (KNOWLEDGE K175)
    TT_CT16    : boolean := false;  -- tile path for a frame in PSMCT16 and PSMCT16S (KNOWLEDGE K182)
    TT_PREF    : boolean := false;  -- prefetch in the cache of each texture lane (KNOWLEDGE K182)
    TT_LOOK    : natural := 0;      -- look ahead quads of each texture lane (KNOWLEDGE K183)
    TT_SBUF    : boolean := false;  -- line buffer of each texture lane (KNOWLEDGE K184)
    XF_GROUP   : boolean := false;  -- 4 pixels in each clock for aligned PSMT4 transfers (KNOWLEDGE K188)
    TT_SBOX    : boolean := false;  -- gs_tile checks a textured SPRITE with its rectangle (KNOWLEDGE K196)
    TT_SUFAST  : boolean := false;  -- faster setup of gs_tri_dda (KNOWLEDGE K200)
    TT_COV2    : boolean := false;  -- second gs_tri_cov for the queued triangle (KNOWLEDGE K200)
    TT_SPAN    : boolean := false;  -- span scan of gs_tri_cov in the tile mode (KNOWLEDGE K266)
    CH_PRIM    : boolean := false;  -- a PRIM write with the same value does not end a tile chain (KNOWLEDGE K232)
    XF_TILE    : boolean := false;  -- aligned PSMCT32 transfers through the tile port (KNOWLEDGE K233)
    CH_FAST    : natural := 0       -- faster tile chain (KNOWLEDGE K239): sum of 1, 2 and 4, see gs_core
  );
end entity gs_core_tb;

architecture sim of gs_core_tb is

  constant MEM_WORDS : natural := 1024 * 1024;

  signal clk         : std_logic := '0';
  signal i_reset     : std_logic := '1';
  signal i_valid     : std_logic := '0';
  signal o_ready     : std_logic;
  signal i_path      : std_logic_vector(1 downto 0) := "11";
  signal i_data      : std_logic_vector(127 downto 0) := (others => '0');
  signal i_gif_reset : std_logic := '0';
  signal o_mem_valid : std_logic;
  signal i_mem_ready : std_logic := '1';
  signal o_mem_addr  : std_logic_vector(19 downto 0);
  signal o_mem_be    : std_logic_vector(3 downto 0);
  signal o_mem_nmask : std_logic_vector(7 downto 0);
  signal o_mem2_valid : std_logic;
  signal i_mem2_ready : std_logic;
  signal m2_en        : std_logic := '1';
  signal o_mem2_addr  : std_logic_vector(19 downto 0);
  signal o_mem2_be    : std_logic_vector(3 downto 0);
  signal o_mem2_nmask : std_logic_vector(7 downto 0);
  signal o_mem2_data  : std_logic_vector(31 downto 0);
  signal mem2_writes  : natural := 0;
  signal o_mem_data  : std_logic_vector(31 downto 0);
  signal o_idle      : std_logic;
  signal o_img_valid : std_logic;
  signal o_flags     : std_logic_vector(15 downto 0);
  signal o_prims     : unsigned(31 downto 0);
  signal o_sprites   : unsigned(31 downto 0);
  signal o_tris      : unsigned(31 downto 0);
  signal o_lines     : unsigned(31 downto 0);
  signal o_skipped   : unsigned(31 downto 0);
  signal o_reads     : unsigned(31 downto 0);
  signal o_tex_pix   : unsigned(31 downto 0);
  signal o_img_qw    : unsigned(31 downto 0);
  signal o_xfer_wr   : unsigned(31 downto 0);
  signal o_clut_ld   : unsigned(31 downto 0);
  signal o_rd_valid  : std_logic;
  signal i_rd_ready  : std_logic := '1';
  signal o_rd_addr   : std_logic_vector(19 downto 0);
  signal i_rd_valid  : std_logic := '0';
  signal o_tl_valid  : std_logic;
  signal o_tl_addr   : std_logic_vector(19 downto 0);
  signal i_tl_ready  : std_logic := '1';
  signal i_tl_rsp    : std_logic := '0';
  signal i_tl_miss   : std_logic := '0';
  signal i_tl_data   : std_logic_vector(511 downto 0) := (others => '0');
  signal tl_lines, tl_misses : natural := 0;
  signal i_rd_data   : std_logic_vector(31 downto 0) := (others => '0');
  signal o_tir_valid, o_tir_sel, o_tiw_valid, o_tiw_sel, o_tir_sel2 : std_logic;
  signal tr_slot : natural range 0 to 2;
  signal i_tir_ready, i_tir_miss, i_tir_rvalid, i_tiw_ready, i_tiw_miss : std_logic := '0';
  -- tile port model: random ready, and the page of a tile miss (blocked until a word access loads it)
  signal tir_rdy, tiw_rdy, ti_blk_s : std_logic := '0';
  signal ti_pg_s     : std_logic_vector(8 downto 0) := (others => '0');
  type pg2_t is array (0 to 1) of std_logic_vector(8 downto 0);
  type pg3_t is array (0 to 2) of std_logic_vector(8 downto 0);
  signal trg_pg : pg3_t := (others => (others => '0'));            -- page registers of the read slots
  signal twg_pg : pg2_t := (others => (others => '0'));            -- page registers of the write slots
  signal trg_v  : std_logic_vector(0 to 2) := "000";
  signal twg_v  : std_logic_vector(0 to 1) := "00";
  signal o_tir_addr, o_tiw_addr : std_logic_vector(16 downto 0);
  signal o_tir_addr2 : std_logic_vector(16 downto 0);
  signal tir_a       : std_logic_vector(16 downto 0);   -- address of the tile read request (o_tir_addr2 with o_tir_sel2)
  signal i_tir_rdata, o_tiw_data : std_logic_vector(255 downto 0) := (others => '0');
  signal o_tiw_be    : std_logic_vector(31 downto 0);
  signal o_ti_tiles, o_ti_pixels : std_logic_vector(31 downto 0);
  signal ti_reads, ti_writes, ti_misses, ti_loads : natural := 0;   -- ti_loads: word reads of the tile stage (page load)

  signal dump_req    : natural := 0;
  signal dump_done   : natural := 0;
  signal clr_req     : natural := 0;                 -- clear of the memory model at a GS reset in the stream
  signal clr_done    : natural := 0;
  signal mid_rst     : boolean := false;             -- a GS reset came after the first quadword
  signal dump_words  : natural := 0;
  signal mem_writes  : natural := 0;
  signal mem_reads   : natural := 0;
  signal mem_errors  : natural := 0;
  signal img_count   : natural := 0;
  signal clocks      : natural := 0;
  signal finished    : boolean := false;
  signal ref_errors  : natural := 0;
  signal i_perf_sel  : std_logic_vector(3 downto 0) := (others => '0');
  signal o_perf      : unsigned(31 downto 0);

  type mem_t is array (0 to MEM_WORDS - 1) of std_logic_vector(31 downto 0);
  type mem_ptr is access mem_t;

begin

  clk <= not clk after 5 ns when not finished else clk;
  i_mem2_ready <= '1' when o_mem2_valid = '1' and o_mem_valid = '1' and i_mem_ready = '1' and m2_en = '1' and
                           o_mem2_addr /= o_mem_addr else '0';
  -- tile port (as gs_pcache): a request is ready only if the page register of its slot holds its page and is valid.
  -- A request loads the page register of its slot. Thus a request of a new page waits one clock.
  tr_slot <= 2 when o_tir_sel2 = '1' else 1 when o_tir_sel = '1' else 0;
  tir_a   <= o_tir_addr2 when o_tir_sel2 = '1' else o_tir_addr;
  i_tir_ready <= tir_rdy when trg_v(tr_slot) = '1' and trg_pg(tr_slot) = tir_a(16 downto 8) and
                              not (ti_blk_s = '1' and tir_a(16 downto 8) = ti_pg_s) else '0';
  i_tiw_ready <= tiw_rdy when twg_v(to_integer(unsigned'('0' & o_tiw_sel))) = '1' and
                              twg_pg(to_integer(unsigned'('0' & o_tiw_sel))) = o_tiw_addr(16 downto 8) and
                              not (ti_blk_s = '1' and o_tiw_addr(16 downto 8) = ti_pg_s) else '0';

  dut : entity work.gs_core
    generic map (TEX_COMPACT => TEX_COMPACT, LIN_FIXED => LIN_FIXED, LIN_DIRECT => LIN_DIRECT, LIN_FASTSUB => LIN_FASTSUB, LIN_SHORT => LIN_SHORT, PIX_SHORT => PIX_SHORT, SB_FAST => SB_FAST, FAST_FP => FAST_FP, TEX_HUM => TEX_HUM, TRI_COV => TRI_COV, TRI_FIXED => TRI_FIXED,
                 TT_ZPART => TT_ZPART,
                 TILE_RQ  => TILE_RQ,
                 TEX_LINE => TEX_LINE, DUAL_WR => DUAL_WR, TILE => TILE, TTILE => TTILE, TCOPY => TCOPY, TT_ZPRE => TT_ZPRE, SPR_FIXED => SPR_FIXED, PERF_CLASS => PERF_CLASS, TT_NOTEX => TT_NOTEX, TT_NEAR => TT_NEAR, TT_LANES => TT_LANES, CHAIN => CHAIN, TT_PIPE => TT_PIPE, PROBE_T => PROBE_T, PROBE_P => PROBE_P, OVL_RECT => OVL_RECT, TEX_PREF => TEX_PREF, TEX_LOOK => TEX_LOOK, TT_SET_BITS => TT_SET_BITS, TT_CT16 => TT_CT16, TT_PREF => TT_PREF, TT_LOOK => TT_LOOK, TT_SBUF => TT_SBUF, XF_GROUP => XF_GROUP, TT_SBOX => TT_SBOX, TT_SUFAST => TT_SUFAST, TT_COV2 => TT_COV2, TT_SPAN => TT_SPAN, CH_PRIM => CH_PRIM, XF_TILE => XF_TILE, CH_FAST => CH_FAST)
    port map (
      i_ti_quiet => '1',
      o_tir_valid => o_tir_valid, o_tir_sel => o_tir_sel, o_tir_sel2 => o_tir_sel2, o_tir_addr => o_tir_addr, o_tir_addr2 => o_tir_addr2, i_tir_ready => i_tir_ready,
      i_tir_miss => i_tir_miss, i_tir_rvalid => i_tir_rvalid, i_tir_rdata => i_tir_rdata,
      o_tiw_valid => o_tiw_valid, o_tiw_sel => o_tiw_sel, o_tiw_addr => o_tiw_addr, o_tiw_data => o_tiw_data,
      o_tiw_be => o_tiw_be, i_tiw_ready => i_tiw_ready, i_tiw_miss => i_tiw_miss,
      o_ti_tiles => o_ti_tiles, o_ti_pixels => o_ti_pixels,
      o_mem2_valid => o_mem2_valid, i_mem2_ready => i_mem2_ready, o_mem2_addr => o_mem2_addr,
      o_mem2_be => o_mem2_be, o_mem2_nmask => o_mem2_nmask, o_mem2_data => o_mem2_data,
      o_tl_valid => o_tl_valid, o_tl_addr => o_tl_addr, i_tl_ready => i_tl_ready, i_tl_rsp => i_tl_rsp,
      i_tl_miss => i_tl_miss, i_tl_data => i_tl_data,
      clk         => clk,
      i_reset     => i_reset,
      i_valid     => i_valid,
      o_ready     => o_ready,
      i_path      => i_path,
      i_data      => i_data,
      i_gif_reset => i_gif_reset,
      o_mem_valid => o_mem_valid,
      i_mem_ready => i_mem_ready,
      o_mem_addr  => o_mem_addr,
      o_mem_be    => o_mem_be,
      o_mem_nmask => o_mem_nmask,
      o_mem_data  => o_mem_data,
      o_rd_valid  => o_rd_valid,
      i_rd_ready  => i_rd_ready,
      o_rd_addr   => o_rd_addr,
      i_rd_valid  => i_rd_valid,
      i_rd_data   => i_rd_data,
      o_idle      => o_idle,
      o_img_valid => o_img_valid,
      o_flags     => o_flags,
      o_prims     => o_prims,
      o_sprites   => o_sprites,
      o_tris      => o_tris,
      o_lines     => o_lines,
      o_skipped   => o_skipped,
      o_reads     => o_reads,
      o_tex_pix   => o_tex_pix,
      o_img_qw    => o_img_qw,
      o_xfer_wr   => o_xfer_wr,
      o_clut_ld   => o_clut_ld,
      i_perf_sel  => i_perf_sel,
      o_perf      => o_perf
    );

  -- clock counter and time limit
  count_proc : process (clk)
  begin
    if rising_edge(clk) then
      clocks <= clocks + 1;
      assert clocks < MAX_CLOCKS report "FAIL: time limit" severity failure;
      if o_img_valid = '1' then
        img_count <= img_count + 1;
      end if;
    end if;
  end process;

  -- memory model: write port and dump of the memory
  memory : process (clk, dump_req, clr_req)
    variable mem    : mem_ptr := new mem_t'(others => (others => '0'));
    variable lfsr   : unsigned(15 downto 0) := x"ACE1";
    variable a      : natural;
    variable w      : std_logic_vector(31 downto 0);
    variable nonzero: natural;
    -- queue of read responses: data and the clock number when the response is due
    type q_data_t is array (0 to 63) of std_logic_vector(31 downto 0);
    type q_due_t  is array (0 to 63) of natural;
    variable q_data : q_data_t;
    variable q_due  : q_due_t;
    variable q_wr   : natural range 0 to 63 := 0;
    variable q_rd   : natural range 0 to 63 := 0;
    variable q_n    : natural := 0;
    variable last_due : natural := 0;
    variable due    : natural;
    variable loaded : boolean := false;
    variable tnow    : natural := 0;
    file f          : text;
    variable status : file_open_status;
    variable l      : line;
    variable ref    : mem_ptr;
    variable ra     : std_logic_vector(19 downto 0);
    variable rd     : std_logic_vector(31 downto 0);
    variable nbad   : natural;
    -- line port: one request at a time
    variable tl_busy : boolean := false;
    variable tl_due  : natural := 0;
    variable tl_la   : natural := 0;
    variable tl_late : boolean := false;
    variable tl_ms   : boolean := false;
    -- tile port: queue of the read responses, block after a miss
    type tq_data_t is array (0 to 31) of std_logic_vector(255 downto 0);
    type tq_due_t  is array (0 to 31) of natural;
    variable tq_data : tq_data_t;
    variable tq_due  : tq_due_t;
    variable tq_wr, tq_rd : natural range 0 to 31 := 0;
    variable tq_n    : natural := 0;
    variable ti_blk  : boolean := false;
    variable ti_pg   : std_logic_vector(8 downto 0) := (others => '0');   -- page of the tile miss
    variable ta      : natural;
  begin
    if not loaded then
      loaded := true;
      if MEMIN /= "" then
        file_open(status, f, MEMIN, read_mode);
        assert status = open_ok report "cannot open " & MEMIN severity failure;
        while not endfile(f) loop
          readline(f, l);
          next when l'length = 0;
          hread(l, ra);
          hread(l, rd);
          mem(to_integer(unsigned(ra))) := rd;
        end loop;
        file_close(f);
      end if;
    end if;
    if rising_edge(clk) then
      tnow := tnow + 1;
      -- tile port
      i_tir_rvalid <= '0';
      i_tir_miss   <= '0';
      i_tiw_miss   <= '0';
      if tq_n > 0 and tq_due(tq_rd) <= tnow then
        i_tir_rvalid <= '1';
        i_tir_rdata  <= tq_data(tq_rd);
        tq_rd := (tq_rd + 1) mod 32;
        tq_n  := tq_n - 1;
      end if;
      -- A miss makes its page (ti_pg) not on chip until a word read or a word write loads it, as in gs_pcache. A
      -- request of an other page is served. Each request of the page that is not on chip gets a miss (the early Z
      -- test of gs_ttile does not load the page after a miss, KNOWLEDGE K263).
      if o_tir_valid = '1' and i_tir_ready = '1' then
        assert tq_n < 32 report "FAIL: tile read queue full" severity failure;
        ta := to_integer(unsigned(tir_a)) * 8;
        for k in 0 to 7 loop
          tq_data(tq_wr)(32 * k + 31 downto 32 * k) := mem(ta + k);
        end loop;
        tq_due(tq_wr) := tnow + 4;
        tq_wr := (tq_wr + 1) mod 32;
        tq_n  := tq_n + 1;
        ti_reads <= ti_reads + 1;
      elsif o_tir_valid = '1' and ti_blk and tir_a(16 downto 8) = ti_pg then
        i_tir_miss <= '1';
      elsif o_tir_valid = '1' and not ti_blk and MEM_READY /= 0 and lfsr(13 downto 10) = "0000" then
        ti_blk := true;
        ti_pg  := tir_a(16 downto 8);
        i_tir_miss <= '1';
        ti_misses <= ti_misses + 1;
      end if;
      if o_tiw_valid = '1' and i_tiw_ready = '1' then
        ta := to_integer(unsigned(o_tiw_addr)) * 8;
        for k in 0 to 7 loop
          w := mem(ta + k);
          for i in 0 to 3 loop
            if o_tiw_be(4 * k + i) = '1' then
              w(8 * i + 7 downto 8 * i) := o_tiw_data(32 * k + 8 * i + 7 downto 32 * k + 8 * i);
            end if;
          end loop;
          mem(ta + k) := w;
        end loop;
        ti_writes <= ti_writes + 1;
      elsif o_tiw_valid = '1' and ti_blk and o_tiw_addr(16 downto 8) = ti_pg then
        i_tiw_miss <= '1';
      elsif o_tiw_valid = '1' and not ti_blk and MEM_READY /= 0 and lfsr(9 downto 6) = "0000" then
        ti_blk := true;
        ti_pg  := o_tiw_addr(16 downto 8);
        i_tiw_miss <= '1';
        ti_misses <= ti_misses + 1;
      end if;
      -- page registers: a request loads the register of its slot (valid if the page is on chip)
      if o_tir_valid = '1' then
        trg_pg(tr_slot) <= tir_a(16 downto 8);
        if ti_blk and tir_a(16 downto 8) = ti_pg then
          trg_v(tr_slot) <= '0';
        else
          trg_v(tr_slot) <= '1';
        end if;
      end if;
      if o_tiw_valid = '1' then
        twg_pg(to_integer(unsigned'('0' & o_tiw_sel))) <= o_tiw_addr(16 downto 8);
        if ti_blk and o_tiw_addr(16 downto 8) = ti_pg then
          twg_v(to_integer(unsigned'('0' & o_tiw_sel))) <= '0';
        else
          twg_v(to_integer(unsigned'('0' & o_tiw_sel))) <= '1';
        end if;
      end if;
      if o_rd_valid = '1' and i_rd_ready = '1' then
        if ti_blk then
          ti_loads <= ti_loads + 1;
        end if;
        ti_blk := false;
      end if;
      -- a word write into the page of the miss also loads the page (gs_pcache: read-modify-write, XF_TILE spill)
      if o_mem_valid = '1' and i_mem_ready = '1' and o_mem_addr(19 downto 11) = ti_pg then
        ti_blk := false;
      end if;
      if MEM_READY = 0 then
        tir_rdy <= '1';
        tiw_rdy <= '1';
      else
        tir_rdy <= lfsr(1) or lfsr(4);
        tiw_rdy <= lfsr(2) or lfsr(5);
      end if;
      if ti_blk then ti_blk_s <= '1'; else ti_blk_s <= '0'; end if;
      ti_pg_s <= ti_pg;
      -- line port: the words of the clock of the request (before the write of this clock), or of the response
      i_tl_rsp  <= '0';
      i_tl_miss <= '0';
      if tl_busy and tl_due <= tnow then
        tl_busy := false;
        if tl_ms then
          i_tl_miss <= '1';
          tl_misses <= tl_misses + 1;
        else
          i_tl_rsp <= '1';
          tl_lines <= tl_lines + 1;
          if tl_late then
            for k in 0 to 15 loop
              i_tl_data(32 * k + 31 downto 32 * k) <= mem(tl_la * 16 + k);
            end loop;
          end if;
        end if;
      end if;
      if o_tl_valid = '1' and i_tl_ready = '1' then
        assert not tl_busy report "FAIL: line request while a line request is open" severity failure;
        tl_busy := true;
        tl_la   := to_integer(unsigned(o_tl_addr(19 downto 4)));
        tl_due  := tnow + TL_LAT;
        tl_late := false;
        tl_ms   := false;
        if MEM_READY /= 0 then
          tl_due  := tl_due + to_integer(lfsr(9 downto 8));
          tl_late := lfsr(10) = '1';
          tl_ms   := lfsr(13 downto 11) = "000";
        end if;
        for k in 0 to 15 loop
          i_tl_data(32 * k + 31 downto 32 * k) <= mem(tl_la * 16 + k);
        end loop;
      end if;
      if tl_busy or MEM_READY = 0 then
        i_tl_ready <= '0' when tl_busy else '1';
      else
        i_tl_ready <= '0' when lfsr(3 downto 2) = "00" else '1';
      end if;
      -- read request: take the old word now, answer after the latency
      if o_rd_valid = '1' and i_rd_ready = '1' then
        a := to_integer(unsigned(o_rd_addr));
        due := tnow + RD_LAT;
        if MEM_READY /= 0 then
          due := due + to_integer(lfsr(7 downto 6));
        end if;
        if due <= last_due then
          due := last_due + 1;
        end if;
        last_due := due;
        assert q_n < 64 report "FAIL: read queue full" severity failure;
        q_data(q_wr) := mem(a);
        q_due(q_wr)  := due;
        q_wr := (q_wr + 1) mod 64;
        q_n  := q_n + 1;
        mem_reads <= mem_reads + 1;
      end if;
      i_rd_valid <= '0';
      if q_n > 0 and q_due(q_rd) <= tnow then
        i_rd_valid <= '1';
        i_rd_data  <= q_data(q_rd);
        q_rd := (q_rd + 1) mod 64;
        q_n  := q_n - 1;
      end if;
      if o_mem_valid = '1' and i_mem_ready = '1' then
        a := to_integer(unsigned(o_mem_addr));
        if o_mem_nmask = "00000000" or o_mem_be = "0000" then
          mem_errors <= mem_errors + 1;
          report "FAIL: write without byte enable" severity error;
        end if;
        -- the byte enable must be the OR of the two nibble enables of the byte
        for i in 0 to 3 loop
          if o_mem_be(i) /= (o_mem_nmask(2 * i) or o_mem_nmask(2 * i + 1)) then
            mem_errors <= mem_errors + 1;
            report "FAIL: byte enable and nibble mask differ" severity error;
          end if;
        end loop;
        w := mem(a);
        for i in 0 to 7 loop
          if o_mem_nmask(i) = '1' then
            w(4 * i + 3 downto 4 * i) := o_mem_data(4 * i + 3 downto 4 * i);
          end if;
        end loop;
        mem(a) := w;
        mem_writes <= mem_writes + 1;
        if i_mem2_ready = '1' then
          a := to_integer(unsigned(o_mem2_addr));
          if o_mem2_nmask = "00000000" or o_mem2_be = "0000" then
            mem_errors <= mem_errors + 1;
            report "FAIL: write without byte enable (port 2)" severity error;
          end if;
          w := mem(a);
          for i in 0 to 7 loop
            if o_mem2_nmask(i) = '1' then
              w(4 * i + 3 downto 4 * i) := o_mem2_data(4 * i + 3 downto 4 * i);
            end if;
          end loop;
          mem(a) := w;
          mem_writes  <= mem_writes + 2;
          mem2_writes <= mem2_writes + 1;
        end if;
      end if;
      if MEM_READY = 0 then
        i_mem_ready <= '1';
        m2_en <= '1';
      else
        m2_en <= lfsr(7) or lfsr(9);
        lfsr := lfsr(14 downto 0) & (lfsr(15) xor lfsr(13) xor lfsr(12) xor lfsr(10));
        i_mem_ready <= '0' when lfsr(1 downto 0) = "00" else '1';
      end if;
      if MEM_READY = 0 then
        i_rd_ready <= '1';
      else
        i_rd_ready <= '0' when lfsr(5 downto 4) = "00" else '1';
      end if;
    end if;
    -- a GS reset in the stream: the fork runtime sets the GS memory to zero (MEM_CTRL CLEAR, as render_reset of the
    -- CPU GS)
    if clr_req /= clr_done and clr_req'event then
      for i in 0 to MEM_WORDS - 1 loop
        mem(i) := (others => '0');
      end loop;
      clr_done <= clr_req;
    end if;
    if dump_req /= dump_done and dump_req'event then
      file_open(status, f, MEMOUT, write_mode);
      assert status = open_ok report "cannot write " & MEMOUT severity failure;
      nonzero := 0;
      for i in 0 to MEM_WORDS - 1 loop
        if mem(i) /= x"00000000" then
          write(l, to_hstring(to_unsigned(i, 20)) & " " & to_hstring(mem(i)));
          writeline(f, l);
          nonzero := nonzero + 1;
        end if;
      end loop;
      file_close(f);
      dump_words <= nonzero;
      if REFMEM /= "" then
        ref := new mem_t'(others => (others => '0'));
        file_open(status, f, REFMEM, read_mode);
        assert status = open_ok report "cannot open " & REFMEM severity failure;
        while not endfile(f) loop
          readline(f, l);
          next when l'length = 0;
          hread(l, ra);
          hread(l, rd);
          ref(to_integer(unsigned(ra))) := rd;
        end loop;
        file_close(f);
        nbad := 0;
        for i in 0 to MEM_WORDS - 1 loop
          if mem(i) /= ref(i) then
            if nbad < 5 then
              report "FAIL: word " & to_hstring(to_unsigned(i, 20)) & " is " & to_hstring(mem(i)) & ", reference "
                & to_hstring(ref(i)) severity error;
            end if;
            nbad := nbad + 1;
          end if;
        end loop;
        deallocate(ref);
        ref_errors <= nbad;
      end if;
      dump_done  <= dump_req;
    end if;
  end process;

  stimulus : process
    file f              : text;
    variable status     : file_open_status;
    variable l          : line;
    variable tag        : character;
    variable path       : integer;
    variable data       : std_logic_vector(127 downto 0);
    variable quadwords  : natural := 0;
    variable errors     : natural := 0;
    variable start_clk  : natural;
    variable ok         : boolean;
    variable idle_n     : natural;
    type perf_t is array (0 to 15) of natural;
    variable pv         : perf_t;
    function perf_name return string is
      function pick(condition : boolean; yes_name, no_name : string) return string is
      begin
        if condition then return yes_name; else return no_name; end if;
      end function;
    begin
      if not PERF_CLASS then
        return "clocks busy ovl_clocks ovl_pixels ovl_prims tex_prims wr_stall rd_stall reads writes pixels texels sb_hit_wait sb_full_wait tc_fills tc_wait";
      end if;
      return "clocks busy " & pick(TT_ZPRE, "zp_en zr_rdy", "ovl_clocks sprite") & " tex_sprite triangle "
        & pick(DUAL_WR, pick(TTILE, "tile", "credit_wait"), "wr_stall") & " "
        & pick(TT_ZPRE, "zr_miss", pick(DUAL_WR and TTILE, "ovl_sprite", "rd_stall")) & " "
        & pick(DUAL_WR, "no_pixel pixels", "reads writes") & " tex_triangle busy_no_src "
        & pick(DUAL_WR, pick(TTILE, "lane_fills lane_wait", "second_write haz_wait"), "sprite_wait issue_wait") & " "
        & pick(TT_ZPRE, "zr_rv z_reject", "tc_fills tc_wait");
    end function;
    constant COUNT_WR_STALL : boolean := (PERF_CLASS and not DUAL_WR) or (not PERF_CLASS and not TRI_COV);
    constant COUNT_RD_STALL : boolean := not (PERF_CLASS and (TT_ZPRE or (DUAL_WR and TTILE)));

    procedure error(msg : string) is
    begin
      errors := errors + 1;
      report "FAIL: " & msg severity error;
    end procedure;

    procedure tick is
    begin
      wait until rising_edge(clk);
    end procedure;
  begin
    i_reset <= '1';
    tick; tick; tick;
    i_reset <= '0';
    tick;
    file_open(status, f, STIM, read_mode);
    assert status = open_ok report "cannot open " & STIM severity failure;
    start_clk := clocks;
    while not endfile(f) loop
      readline(f, l);
      next when l'length = 0;
      read(l, tag);
      case tag is
        when 'G' =>
          read(l, path);
          hread(l, data);
          i_path  <= std_logic_vector(to_unsigned(path, 2));
          i_data  <= data;
          i_valid <= '1';
          loop
            tick;
            exit when o_ready = '1';
          end loop;
          i_valid <= '0';
          quadwords := quadwords + 1;
        when 'X' =>
          i_gif_reset <= '1';
          tick;
          i_gif_reset <= '0';
        when 'Z' =>
          if quadwords /= 0 then
            -- a GS reset in the stream (CSR RESET of the game): the core must be idle, as in the fork runtime
            idle_n := 0;
            while idle_n < 8 loop
              tick;
              if o_idle = '1' then
                idle_n := idle_n + 1;
              else
                idle_n := 0;
              end if;
            end loop;
            mid_rst <= true;
            clr_req <= clr_req + 1;
            wait until clr_done = clr_req;
          end if;
          i_reset <= '1';
          tick; tick;
          i_reset <= '0';
          tick;
        when 'R' =>
          error("read of GS memory (not supported)");
        when 'V' =>
          -- wait until the core has finished
          idle_n := 0;
          while idle_n < 8 loop
            tick;
            if o_idle = '1' then
              idle_n := idle_n + 1;
            else
              idle_n := 0;
            end if;
          end loop;
          dump_req <= dump_req + 1;
          wait until dump_done = dump_req;
          report "gs_core_tb: " & integer'image(quadwords) & " quadwords, "
            & integer'image(to_integer(o_prims)) & " primitives, "
            & integer'image(to_integer(o_sprites)) & " sprites, "
            & integer'image(to_integer(o_tris)) & " triangles, "
            & integer'image(to_integer(o_lines)) & " lines and points, "
            & integer'image(to_integer(o_skipped)) & " skipped by the alpha test, "
            & integer'image(mem_writes) & " memory writes, "
            & integer'image(mem_reads) & " memory reads, "
            & integer'image(dump_words) & " words that are not zero, "
            & integer'image(clocks - start_clk) & " clocks";
          report "gs_core_tb: " & integer'image(to_integer(o_img_qw)) & " IMAGE quadwords, "
            & integer'image(to_integer(o_xfer_wr)) & " transfer writes, "
            & integer'image(to_integer(o_tex_pix)) & " textured pixels, "
            & integer'image(to_integer(o_clut_ld)) & " CLUT loads";
          report "gs_core_tb: clocks for each memory write: "
            & real'image(real(clocks - start_clk) / real(mem_writes))
            & ", memory ready mode " & integer'image(MEM_READY);
          if (o_flags and not std_logic_vector(to_unsigned(ALLOW_FLAGS, 16))) /= x"0000" then
            error("flags of unsupported features: " & to_hstring(o_flags));
          elsif o_flags /= x"0000" then
            report "gs_core_tb: flags " & to_hstring(o_flags) & " are set, but allowed by ALLOW_FLAGS";
          end if;
          -- TTILE: a page touch of a line fill and a page load of gs_tile can use one read. Then the counters differ.
          if not TTILE and not mid_rst and to_integer(o_reads) + ti_loads /= mem_reads then
            error("read counter of the core and of the memory model differ");
          end if;
          if img_count /= to_integer(o_img_qw) then
            report "gs_core_tb: IMAGE quadwords seen " & integer'image(img_count) & ", with a transfer " & integer'image(to_integer(o_img_qw));
          end if;
          if mem_errors /= 0 then
            error("memory errors");
          end if;
          if ref_errors /= 0 then
            error(integer'image(ref_errors) & " words differ from the reference memory " & REFMEM);
          elsif REFMEM /= "" then
            report "gs_core_tb: memory = reference memory " & REFMEM;
          end if;
          -- performance counters: select k, the value comes one clock later
          for k in 0 to 15 loop
            i_perf_sel <= std_logic_vector(to_unsigned(k, 4));
            tick; tick;
            pv(k) := to_integer(o_perf);
          end loop;
          report "gs_core_tb: counters (" & PERF_NAME & "): " & integer'image(pv(0)) & " " & integer'image(pv(1)) & " "
            & integer'image(pv(2)) & " " & integer'image(pv(3)) & " " & integer'image(pv(4)) & " " & integer'image(pv(5))
            & " " & integer'image(pv(6)) & " " & integer'image(pv(7)) & " " & integer'image(pv(8)) & " "
            & integer'image(pv(9)) & " " & integer'image(pv(10)) & " " & integer'image(pv(11)) & " "
            & integer'image(pv(12)) & " " & integer'image(pv(13)) & " " & integer'image(pv(14)) & " " & integer'image(pv(15));
          if TILE then
            report "gs_core_tb: tile stage: " & integer'image(to_integer(unsigned(o_ti_tiles))) & " tiles, "
              & integer'image(to_integer(unsigned(o_ti_pixels))) & " pixels, " & integer'image(ti_reads) & " tile reads, "
              & integer'image(ti_writes) & " tile writes, " & integer'image(ti_misses) & " misses";
          end if;
          -- In class mode with two write ports, 8 and 9 count issue events, not memory transfers.
          if not (PERF_CLASS and DUAL_WR) and pv(8) /= mem_reads and not mid_rst then
            error("counter of the accepted reads differs from the memory model");
          end if;
          if not (PERF_CLASS and DUAL_WR) and pv(9) + mem2_writes /= mem_writes and not mid_rst then
            error("counter of the accepted writes differs from the memory model");
          end if;
          if not PERF_CLASS and pv(11) /= to_integer(o_tex_pix) then
            error("counter of the texel items differs from the textured pixels");
          end if;
          if MEM_READY = 0 and ((COUNT_WR_STALL and pv(6) /= 0) or (COUNT_RD_STALL and pv(7) /= 0)) then
            error("stall counters are not 0 with MEM_READY 0");
          end if;
          -- Class counters 4, 5 and 10 describe separate primitives. Counter 11 requires an idle source.
          if PERF_CLASS and pv(4) + pv(5) + pv(10) + pv(11) > pv(1) then
            error("primitive classes and clocks without a source exceed busy clocks");
          end if;
          if pv(1) > pv(0) or (not PERF_CLASS and
             (pv(4) > pv(5) or pv(3) > pv(11) or pv(12) > pv(2) or pv(13) > pv(2) or
              (16 * pv(14) > pv(8) and not TEX_LINE) or pv(15) > pv(1))) then
            error("counters are not consistent");
          end if;
          -- OVL_RECT removes the overlap rule of some sprites that the model of core_random still counts (K161, K177)
          if not PERF_CLASS and OVL_PRIMS >= 0 and not mid_rst and
             (pv(4) > OVL_PRIMS or (pv(4) /= OVL_PRIMS and not OVL_RECT)) then
            error("textured primitives with the overlap rule: " & integer'image(pv(4)) & ", expected "
              & integer'image(OVL_PRIMS));
          end if;
          if mem_writes = 0 and ti_writes = 0 then
            error("no memory write");
          end if;
          if errors = 0 then
            report "gs_core_tb: PASS (picture compare is done by the program core_picture)";
          else
            report "gs_core_tb: FAIL, errors: " & integer'image(errors) severity failure;
          end if;
          finished <= true;
          stop;
        when others =>
          error("unknown line");
      end case;
    end loop;
    error("no V line in the stimulus file");
    finished <= true;
    stop;
  end process;

end architecture sim;
