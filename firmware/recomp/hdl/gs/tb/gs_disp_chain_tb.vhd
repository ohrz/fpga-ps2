-------------------------------------------------------------------------------
-- Title      : Chain test of the GS display path (PLAN M5ab, M5ad)
-- File       : gs_disp_chain_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-08
-------------------------------------------------------------------------------
-- Description:
-- This testbench joins four units:
--   gs_mem (cache + AXI4 master) <- gs_memarb (client 0 or 1) <- gs_pcrtc (MEM_VAR = true)
--   gs_pcrtc pixel stream -> gs_fbout -> AXI4 write slave (frame buffer in DDR).
-- The GS memory behind gs_mem is the model axi_mem_model (random latency and gaps).
-- The model uses one global array. Thus the frame buffer has its own slave in this
-- file. This slave takes up to 8 write bursts at the same time, has random gaps and
-- a random B latency, and checks the AXI rules and the area of each write.
--
-- The vectors file is the file of pcrtc_vectors. Each frame has the display registers,
-- a memory image and the pixels that the CPU GS gives. The testbench runs these steps for
-- each selected frame:
--  1. Load the image. Mode "host" (frame number mod HOST_EVERY = 0): the old words that
--     are not in the new image get the value 0 and the new words go through client 3 of
--     gs_memarb (word writes). Then a flush (pulse on i_flush) writes the cache to the DDR.
--     The testbench compares the whole DDR model with the reference array. A missing flush
--     gives a difference there. The display path alone cannot see it, because the display
--     reads through the same cache. Mode "direct": the testbench resets all units, writes
--     the array of the model and starts with an empty cache.
--  2. Start gs_pcrtc with the display registers. It reads through gs_memarb.
--     TRAFFIC_PCT > 0 adds two more clients. One client writes the value that the word
--     has already (reference array), the other client reads random words and checks the
--     data. Both clients use the whole memory, half of the requests go near the image.
--     Thus the traffic fills and flushes the lines of the display.
--  3. gs_fbout writes the picture into the frame buffer. After o_frame_done the testbench
--     compares the XRGB8888 words in the buffer o_front with the expected pixels. The
--     picture is in the centre (rules of gs_fbout). It checks that o_front changes, that
--     no frame drops, that all bursts have a response, that no write is outside the
--     picture and that the pixel count is right.
-- The testbench skips frames that are wider than MAX_W. It counts them. Each error stops
-- the simulation with severity failure. The last line is a report with the frames, pixels,
-- clocks, drops and the cache counters.
--
-- Stall and frame drop (K55, K59). With STALL_EN = true (default), o_ready of gs_fbout drives
-- i_ready of gs_pcrtc (together with the random gaps of IN_GAP_PCT). The line buffer cannot
-- overrun, and each drop of a frame is an error. The test counts the clocks where gs_pcrtc
-- has a pixel and gs_fbout holds it (stall clocks).
-- With STALL_EN = false, gs_fbout has no stall into gs_pcrtc. When the line buffer is full,
-- the unit drops the frame. This is the specified behavior of the safety path. It happens with
-- a narrow picture (up to 4 pixels). Each row is one AXI burst of one beat. With the model
-- axi_mem_model, gs_fbout needs about 5 clocks for each row. gs_pcrtc gives a row in 1 to 4 clocks when the pixels are in the cache.
-- After a miss of gs_mem, the waiting pixels leave the FIFO of gs_pcrtc in 1 clock each. One
-- clump of 8 rows (a GS block) alone fills 7 of the 8 rows (LINES). A little more delay of the
-- memory or of the AXI side gives a drop. Frame 211 of the vectors (1 x 2047) is such a frame.
-- A wider row needs more clocks in gs_pcrtc than the 5 clocks of gs_fbout. Then only a slow AXI
-- side can fill the buffer, and the testbench does not accept a drop.
-- DROP_MAX_W is the widest picture (pixels after H_REP) with an accepted drop. 0 (default) means
-- that each drop is an error. With STALL_EN = true the limit is always 0. A drop is correct only
-- if all of these are true:
--  * The line buffer was full. The process p_ovr reads in_started and w_line of gs_fbout with
--    external names. The bit bad_in must rise when LINES rows are in the buffer. The testbench
--    gives only good frames, thus no other cause is possible.
--  * The frame gives one o_frame_drop and no o_frame_done. o_front and o_frame_cnt do not
--    change. o_drop_cnt counts the drop.
--  * The front buffer keeps the picture of the last complete frame (compare with the pixels
--    of that frame).
--  * No write is outside the picture of the back buffer. The next frame is complete.
--
-- Frame selection: a frame runs if FIRST_FRAME <= n <= LAST_FRAME and (n - FIRST_FRAME) mod
-- FRAME_STEP = 0, or if ALWAYS_FROM > 0 and n >= ALWAYS_FROM (the dump frames).
-- Test hooks (generics for the mutation runs): PCRTC_CLIENT (0 or 1), FIFO_DEPTH,
-- STRIDE_BYTES against CHK_STRIDE, SKIP_FLUSH.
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

entity gs_disp_chain_tb is
  generic (
    VECTORS      : string   := "pcrtc_vectors.txt";
    SEED         : positive := 1;
    -- GS memory model
    MAX_LAT      : natural  := 12;
    GAP_PCT      : natural  := 30;
    SET_BITS     : natural range 4 to 8 := 6;
    -- frame buffer slave
    FB_LAT       : natural  := 12;      -- B latency, 0 to FB_LAT clocks
    FB_GAP_PCT   : natural  := 30;
    FB_W         : positive := 640;
    FB_H         : positive := 1096;
    STRIDE_BYTES : positive := 2560;    -- value of gs_fbout
    CHK_STRIDE   : natural  := 0;       -- value of the checker, 0 means STRIDE_BYTES
    H_REP        : positive range 1 to 2 := 1;
    V_REP        : positive range 1 to 2 := 1;
    MAX_W        : positive := 640;
    LINES        : positive := 8;
    STALL_EN     : boolean  := true;    -- gs_fbout stalls gs_pcrtc with o_ready
    -- display and traffic
    PCRTC_CLIENT : natural range 0 to 1 := 0;
    FIFO_DEPTH   : positive := 16;
    IN_GAP_PCT   : natural  := 0;       -- percent of the clocks with a gap in the pixel stream
    TRAFFIC_PCT  : natural  := 0;       -- percent of the clocks with a new traffic request (each client)
    HOST_EVERY   : natural  := 2;       -- 0: no host frame, 1: all, n: every n-th selected frame
    SKIP_FLUSH   : boolean  := false;
    DROP_MAX_W   : natural  := 0;       -- widest picture with an accepted drop, 0: none (see above)
    -- frame selection
    FIRST_FRAME  : positive := 1;
    LAST_FRAME   : positive := 1000000;
    FRAME_STEP   : positive := 1;
    ALWAYS_FROM  : natural  := 201;
    VERBOSE      : natural  := 0
  );
end entity gs_disp_chain_tb;

architecture sim of gs_disp_chain_tb is

  constant N_CL     : natural := 4;
  function chk_s return natural is
  begin
    if CHK_STRIDE = 0 then return STRIDE_BYTES; else return CHK_STRIDE; end if;
  end function;
  constant CHKS     : natural := chk_s;
  function sel_drop_lim return natural is
  begin
    if STALL_EN then return 0; else return DROP_MAX_W; end if;
  end function;
  constant DROP_LIM : natural := sel_drop_lim;
  constant BUF_BYTES : natural := CHKS * FB_H;
  constant MAX_PIX  : natural := MAX_W * 2048;

  -- clients: role 0 = pcrtc, 1 = traffic writer, 2 = traffic reader, 3 = host
  type slot_t is array (0 to 3) of natural;
  function slots return slot_t is
  begin
    if PCRTC_CLIENT = 0 then return (0, 1, 2, 3); else return (1, 2, 0, 3); end if;
  end function;
  constant SLOT : slot_t := slots;

  signal clk : std_logic := '0';
  signal rst : std_logic := '1';

  -- role signals
  signal pc_valid, tw_valid, tr_valid, h_valid : std_logic := '0';
  signal pc_addr, tw_addr, tr_addr, h_addr : std_logic_vector(19 downto 0) := (others => '0');
  signal tw_data, h_data : std_logic_vector(31 downto 0) := (others => '0');
  signal r_valid, r_we, r_ready, r_rvalid : std_logic_vector(3 downto 0) := (others => '0');
  type a20_t is array (0 to 3) of std_logic_vector(19 downto 0);
  type a32_t is array (0 to 3) of std_logic_vector(31 downto 0);
  signal r_addr  : a20_t := (others => (others => '0'));
  signal r_wdata : a32_t := (others => (others => '0'));

  -- vectors of gs_memarb
  signal v_valid, v_ready, v_we, v_rvalid : std_logic_vector(N_CL - 1 downto 0) := (others => '0');
  signal v_addr  : std_logic_vector(20 * N_CL - 1 downto 0) := (others => '0');
  signal v_wdata : std_logic_vector(32 * N_CL - 1 downto 0) := (others => '0');
  signal v_be    : std_logic_vector(4 * N_CL - 1 downto 0) := (others => '0');
  signal v_nmask : std_logic_vector(8 * N_CL - 1 downto 0) := (others => '0');
  signal m_rdata : std_logic_vector(31 downto 0);
  signal a_flush, a_fdone, a_fbusy, a_err : std_logic := '0';

  -- arbiter <-> gs_mem
  signal m_valid, m_ready, m_we, m_rvalid, m_flush, m_fdone, m_idle, m_err : std_logic := '0';
  signal m_addr  : std_logic_vector(19 downto 0) := (others => '0');
  signal m_wdata, m_mrdata : std_logic_vector(31 downto 0) := (others => '0');
  signal m_be    : std_logic_vector(3 downto 0) := (others => '0');
  signal m_nmask : std_logic_vector(7 downto 0) := (others => '0');
  signal cnt_access, cnt_miss, cnt_wb, cnt_fill : std_logic_vector(31 downto 0);

  -- gs_mem <-> model
  signal axi_araddr, axi_awaddr : std_logic_vector(31 downto 0);
  signal axi_arlen, axi_awlen : std_logic_vector(7 downto 0);
  signal axi_arsize, axi_awsize : std_logic_vector(2 downto 0);
  signal axi_arburst, axi_awburst : std_logic_vector(1 downto 0);
  signal axi_arvalid, axi_arready, axi_awvalid, axi_awready : std_logic;
  signal axi_rdata, axi_wdata : std_logic_vector(127 downto 0);
  signal axi_rresp, axi_bresp : std_logic_vector(1 downto 0);
  signal axi_rlast, axi_rvalid, axi_rready, axi_wlast, axi_wvalid, axi_wready, axi_bvalid, axi_bready : std_logic;
  signal axi_wstrb : std_logic_vector(15 downto 0);

  -- pcrtc
  signal p_start : std_logic := '0';
  signal p_pmode, p_smode2, p_fb1, p_fb2, p_d1, p_d2 : std_logic_vector(63 downto 0) := (others => '0');
  signal p_tv, p_pal : std_logic := '0';
  signal p_ready : std_logic := '1';
  signal p_busy, p_info, p_active, p_rd_en : std_logic;
  signal p_width, p_height : std_logic_vector(11 downto 0);
  signal p_rd_addr : std_logic_vector(19 downto 0);
  signal p_valid, p_sof, p_eol, p_eof : std_logic;
  signal p_r, p_g, p_b : std_logic_vector(7 downto 0);

  -- fbout
  signal f_valid, f_sof, f_eol, f_eof : std_logic;
  signal f_ready : std_logic;                 -- o_ready of gs_fbout
  signal stall_clk : natural := 0;            -- clocks with a pixel that gs_fbout holds
  signal f_busy, f_done, f_drop, f_front : std_logic;
  signal f_fcnt, f_dcnt : std_logic_vector(15 downto 0);
  signal fb_awaddr : std_logic_vector(31 downto 0);
  signal fb_awlen : std_logic_vector(7 downto 0);
  signal fb_awsize : std_logic_vector(2 downto 0);
  signal fb_awburst, fb_bresp : std_logic_vector(1 downto 0);
  signal fb_awvalid, fb_awready, fb_wlast, fb_wvalid, fb_wready, fb_bvalid, fb_bready : std_logic := '0';
  signal fb_wdata : std_logic_vector(127 downto 0);
  signal fb_wstrb : std_logic_vector(15 downto 0);

  -- frame buffer slave status
  signal fb_open  : natural := 0;       -- bursts without a response
  signal fb_err   : natural := 0;       -- violations of the slave checks
  signal fb_bursts : natural := 0;
  signal fb_beats : natural := 0;
  signal exp_x0, exp_y0, exp_w, exp_h, exp_back : natural := 0;
  signal exp_on   : std_logic := '0';

  -- line buffer overrun detector (process p_ovr)
  signal ovr_n    : natural := 0;       -- error frames with a full line buffer
  signal ovr_bad  : natural := 0;       -- error frames with another cause

  -- traffic
  signal traffic_on : std_logic := '0';
  signal tr_lo : natural := 0;
  signal tw_n, tr_n, tr_out, tr_err : natural := 0;
  signal rdy : std_logic := '1';

  -- protected memory of the frame buffer
  type fbmem_t is protected
    procedure init (n_in : natural);
    procedure setw (i : natural; v : std_logic_vector(31 downto 0));
    impure function getw (i : natural) return std_logic_vector;
    impure function size return natural;
  end protected fbmem_t;

  type fbmem_t is protected body
    type arr_t is array (natural range <>) of integer;
    type ptr_t is access arr_t;
    variable p : ptr_t;
    variable n : natural := 0;
    procedure init (n_in : natural) is
    begin
      p := new arr_t(0 to n_in - 1);
      n := n_in;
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
    impure function size return natural is
    begin
      return n;
    end function;
  end protected body fbmem_t;

  shared variable fbm : fbmem_t;

  -- Parse a hex number of a text line, starting at position pos (skips blanks)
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

  -- word address for the traffic: half of the requests are near the image
  procedure pick_addr(s1 : inout positive; s2 : inout positive; lo : in natural; a : out natural) is
    variable u1, u2 : real;
    variable r : natural;
  begin
    uniform(s1, s2, u1);
    uniform(s1, s2, u2);
    if u1 < 0.5 then
      r := lo + natural(floor(u2 * 8192.0));
      if r > MEM_WORDS - 1 then r := MEM_WORDS - 1; end if;
    else
      r := natural(floor(u2 * real(MEM_WORDS)));
      if r > MEM_WORDS - 1 then r := MEM_WORDS - 1; end if;
    end if;
    a := r;
  end procedure;

  function sel_mode(h : boolean) return string is
  begin
    if h then return "host"; else return "direct"; end if;
  end function;

begin

  clk <= not clk after 5 ns;

  ---------------------------------------------------------------------------
  -- client mapping
  ---------------------------------------------------------------------------
  r_valid  <= (3 => h_valid, 2 => tr_valid, 1 => tw_valid, 0 => pc_valid);
  r_we     <= (3 => '1', 2 => '0', 1 => '1', 0 => '0');
  r_addr   <= (3 => h_addr, 2 => tr_addr, 1 => tw_addr, 0 => pc_addr);
  r_wdata  <= (3 => h_data, 2 => (others => '0'), 1 => tw_data, 0 => (others => '0'));

  g_map : for r in 0 to 3 generate
    v_valid(SLOT(r))  <= r_valid(r);
    v_we(SLOT(r))     <= r_we(r);
    v_addr(20 * SLOT(r) + 19 downto 20 * SLOT(r))   <= r_addr(r);
    v_wdata(32 * SLOT(r) + 31 downto 32 * SLOT(r))  <= r_wdata(r);
    v_be(4 * SLOT(r) + 3 downto 4 * SLOT(r))        <= "1111";
    v_nmask(8 * SLOT(r) + 7 downto 8 * SLOT(r))     <= x"FF";
    r_ready(r)  <= v_ready(SLOT(r));
    r_rvalid(r) <= v_rvalid(SLOT(r));
  end generate;

  ---------------------------------------------------------------------------
  -- units
  ---------------------------------------------------------------------------
  u_arb : entity work.gs_memarb
    generic map (N_CLIENTS => N_CL)
    port map (
      clk => clk, rst => rst,
      i_valid => v_valid, o_ready => v_ready, i_we => v_we, i_addr => v_addr,
      i_wdata => v_wdata, i_be => v_be, i_nmask => v_nmask,
      o_rvalid => v_rvalid, o_rdata => m_rdata,
      i_flush => a_flush, o_flush_done => a_fdone, o_flush_busy => a_fbusy, o_err => a_err,
      o_m_valid => m_valid, i_m_ready => m_ready, o_m_we => m_we, o_m_addr => m_addr,
      o_m_wdata => m_wdata, o_m_be => m_be, o_m_nmask => m_nmask,
      i_m_rvalid => m_rvalid, i_m_rdata => m_mrdata,
      o_m_flush => m_flush, i_m_flush_done => m_fdone
    );

  u_mem : entity work.gs_mem
    generic map (SET_BITS => SET_BITS)
    port map (
      clk => clk, rst => rst,
      i_valid => m_valid, o_ready => m_ready, i_we => m_we, i_addr => m_addr,
      i_wdata => m_wdata, i_be => m_be, i_nmask => m_nmask,
      o_rvalid => m_rvalid, o_rdata => m_mrdata,
      i_flush => m_flush, o_flush_done => m_fdone, o_idle => m_idle, o_axi_err => m_err,
      o_cnt_access => cnt_access, o_cnt_miss => cnt_miss, o_cnt_wb => cnt_wb, o_cnt_fill => cnt_fill,
      o_axi_araddr => axi_araddr, o_axi_arlen => axi_arlen, o_axi_arsize => axi_arsize,
      o_axi_arburst => axi_arburst, o_axi_arvalid => axi_arvalid, i_axi_arready => axi_arready,
      i_axi_rdata => axi_rdata, i_axi_rresp => axi_rresp, i_axi_rlast => axi_rlast,
      i_axi_rvalid => axi_rvalid, o_axi_rready => axi_rready,
      o_axi_awaddr => axi_awaddr, o_axi_awlen => axi_awlen, o_axi_awsize => axi_awsize,
      o_axi_awburst => axi_awburst, o_axi_awvalid => axi_awvalid, i_axi_awready => axi_awready,
      o_axi_wdata => axi_wdata, o_axi_wstrb => axi_wstrb, o_axi_wlast => axi_wlast,
      o_axi_wvalid => axi_wvalid, i_axi_wready => axi_wready,
      i_axi_bresp => axi_bresp, i_axi_bvalid => axi_bvalid, o_axi_bready => axi_bready
    );

  u_ddr : entity work.axi_mem_model
    generic map (SEED => SEED, MAX_LAT => MAX_LAT, GAP_PCT => GAP_PCT)
    port map (
      clk => clk,
      i_axi_araddr => axi_araddr, i_axi_arlen => axi_arlen, i_axi_arsize => axi_arsize,
      i_axi_arburst => axi_arburst, i_axi_arvalid => axi_arvalid, o_axi_arready => axi_arready,
      o_axi_rdata => axi_rdata, o_axi_rresp => axi_rresp, o_axi_rlast => axi_rlast,
      o_axi_rvalid => axi_rvalid, i_axi_rready => axi_rready,
      i_axi_awaddr => axi_awaddr, i_axi_awlen => axi_awlen, i_axi_awsize => axi_awsize,
      i_axi_awburst => axi_awburst, i_axi_awvalid => axi_awvalid, o_axi_awready => axi_awready,
      i_axi_wdata => axi_wdata, i_axi_wstrb => axi_wstrb, i_axi_wlast => axi_wlast,
      i_axi_wvalid => axi_wvalid, o_axi_wready => axi_wready,
      o_axi_bresp => axi_bresp, o_axi_bvalid => axi_bvalid, i_axi_bready => axi_bready
    );

  u_pcrtc : entity work.gs_pcrtc
    generic map (MEM_VAR => true, FIFO_DEPTH => FIFO_DEPTH)
    port map (
      clk => clk, rst => rst, i_start => p_start,
      i_pmode => p_pmode, i_smode2 => p_smode2, i_dispfb1 => p_fb1, i_dispfb2 => p_fb2,
      i_display1 => p_d1, i_display2 => p_d2, i_tv => p_tv, i_pal => p_pal, i_ready => p_ready,
      o_busy => p_busy, o_info_valid => p_info, o_active => p_active,
      o_width => p_width, o_height => p_height,
      o_rd_en => p_rd_en, o_rd_addr => p_rd_addr, i_rd_data => m_rdata,
      o_rd_valid => pc_valid, i_rd_ready => r_ready(0), i_rd_rvalid => r_rvalid(0),
      o_valid => p_valid, o_sof => p_sof, o_eol => p_eol, o_eof => p_eof,
      o_r => p_r, o_g => p_g, o_b => p_b
    );
  pc_addr <= p_rd_addr;

  -- gaps in the pixel stream: the unit holds the pixel and fbout sees no valid
  p_ready <= rdy and f_ready;
  f_valid <= p_valid and rdy;
  f_sof   <= p_sof and p_valid and rdy;
  f_eol   <= p_eol and p_valid and rdy;
  f_eof   <= p_eof and p_valid and rdy;

  u_fbout : entity work.gs_fbout
    generic map (FB_W => FB_W, FB_H => FB_H, STRIDE_BYTES => STRIDE_BYTES, H_REP => H_REP,
                 V_REP => V_REP, MAX_W => MAX_W, LINES => LINES, STALL_EN => STALL_EN)
    port map (
      clk => clk, rst => rst,
      i_valid => f_valid, i_sof => f_sof, i_eol => f_eol, i_eof => f_eof,
      i_r => p_r, i_g => p_g, i_b => p_b, i_width => p_width, i_height => p_height,
      o_ready => f_ready,
      i_base0 => x"00000000", i_base1 => std_logic_vector(to_unsigned(BUF_BYTES, 32)),
      o_busy => f_busy, o_frame_done => f_done, o_frame_drop => f_drop, o_front => f_front,
      o_frame_cnt => f_fcnt, o_drop_cnt => f_dcnt,
      o_axi_awaddr => fb_awaddr, o_axi_awlen => fb_awlen, o_axi_awsize => fb_awsize,
      o_axi_awburst => fb_awburst, o_axi_awvalid => fb_awvalid, i_axi_awready => fb_awready,
      o_axi_wdata => fb_wdata, o_axi_wstrb => fb_wstrb, o_axi_wlast => fb_wlast,
      o_axi_wvalid => fb_wvalid, i_axi_wready => fb_wready,
      i_axi_bresp => fb_bresp, i_axi_bvalid => fb_bvalid, o_axi_bready => fb_bready
    );

  ---------------------------------------------------------------------------
  -- line buffer overrun detector
  -- gs_fbout sets bad_in for an error frame. The unit tests the line buffer at the first pixel of a
  -- row: LINES rows are started and not yet written (in_started - w_line). The process reads these
  -- signals of gs_fbout with external names. It stores the result of this test in each clock. When
  -- bad_in rises, the stored value of the clock before shows the cause.
  ---------------------------------------------------------------------------
  p_ovr : process (clk)
    alias x_bad     is <<signal .gs_disp_chain_tb.u_fbout.bad_in : std_logic>>;
    alias x_started is <<signal .gs_disp_chain_tb.u_fbout.in_started : natural range 0 to 4095>>;
    alias x_wline   is <<signal .gs_disp_chain_tb.u_fbout.w_line : natural range 0 to 4095>>;
    variable prev_bad  : std_logic := '0';
    variable prev_full : boolean := false;
  begin
    if rising_edge(clk) then
      if x_bad = '1' and prev_bad = '0' then
        if prev_full then ovr_n <= ovr_n + 1; else ovr_bad <= ovr_bad + 1; end if;
      end if;
      prev_bad  := x_bad;
      prev_full := x_started - x_wline >= LINES;
    end if;
  end process;

  ---------------------------------------------------------------------------
  -- stall of gs_fbout: count the clocks where gs_fbout holds a pixel. While the stall holds a pixel,
  -- gs_pcrtc must keep the pixel and its flags (valid, sof, eol, eof and the colour).
  ---------------------------------------------------------------------------
  p_stall : process (clk)
    variable held  : boolean := false;
    variable h_sof, h_eol, h_eof : std_logic;
    variable h_rgb : std_logic_vector(23 downto 0);
  begin
    if rising_edge(clk) then
      if held then
        assert p_valid = '1' and p_sof = h_sof and p_eol = h_eol and p_eof = h_eof and p_r & p_g & p_b = h_rgb
          report "FAIL gs_disp_chain: gs_pcrtc changed the pixel while the stall held it" severity failure;
      end if;
      held := (p_valid = '1' and p_ready = '0');
      h_sof := p_sof; h_eol := p_eol; h_eof := p_eof; h_rgb := p_r & p_g & p_b;
      if p_valid = '1' and rdy = '1' and f_ready = '0' then stall_clk <= stall_clk + 1; end if;
      assert STALL_EN or f_ready = '1' report "FAIL gs_disp_chain: o_ready is low with STALL_EN = false" severity failure;
    end if;
  end process;

  ---------------------------------------------------------------------------
  -- random gaps of the pixel stream
  ---------------------------------------------------------------------------
  p_rdy : process
    variable s1 : positive := SEED + 31;
    variable s2 : positive := 5;
    variable u  : real;
  begin
    wait until rising_edge(clk);
    uniform(s1, s2, u);
    if IN_GAP_PCT > 0 and u * 100.0 < real(IN_GAP_PCT) then rdy <= '0'; else rdy <= '1'; end if;
  end process;

  ---------------------------------------------------------------------------
  -- AXI4 write slave of the frame buffer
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
    variable off, row, col, bufi : natural;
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
        addr := unsigned(fb_awaddr);
        len  := to_integer(unsigned(fb_awlen)) + 1;
        if fb_awburst /= "01" then verr("burst is not INCR"); end if;
        if fb_awsize /= "100" then verr("size is not 16 bytes"); end if;
        if to_integer(addr(11 downto 0)) + len * 16 > 4096 then verr("burst crosses 4 KiB"); end if;
        if addr(3 downto 0) /= "0000" then verr("address is not aligned"); end if;
        if to_integer(addr) + len * 16 > 2 * BUF_BYTES then verr("burst is outside the two buffers"); end if;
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
                off  := (wa + 4 * k) mod BUF_BYTES;
                bufi := (wa + 4 * k) / BUF_BYTES;
                row  := off / CHKS;
                col  := (off mod CHKS) / 4;
                if exp_on = '0' then
                  verr("write without a frame");
                elsif bufi /= exp_back or row < exp_y0 or row >= exp_y0 + exp_h
                      or col < exp_x0 or col >= exp_x0 + exp_w then
                  verr("write outside the picture: buffer " & integer'image(bufi) & " row " &
                       integer'image(row) & " column " & integer'image(col));
                end if;
                if fb_wstrb(4 * k + 3 downto 4 * k) /= "1111" then verr("partial strobe in a word"); end if;
                -- store the word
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
        bv := true;
      else
        if not bv then fb_bvalid <= '0'; end if;
      end if;
      fb_open   <= aq_n + bq_n;
      fb_err    <= errs;
      fb_bursts <= nbur;
      fb_beats  <= nbeat;
    end loop;
  end process;

  ---------------------------------------------------------------------------
  -- traffic: writer of values that the words already have
  ---------------------------------------------------------------------------
  p_tw : process
    variable s1 : positive := SEED + 401;
    variable s2 : positive := 13;
    variable u  : real;
    variable a  : natural;
    variable taken : boolean;
    variable n  : natural := 0;
  begin
    wait until rising_edge(clk);
    taken := tw_valid = '1' and r_ready(1) = '1';
    if taken then
      tw_valid <= '0';
      n := n + 1;
      tw_n <= n;
    end if;
    if (tw_valid = '0' or taken) and traffic_on = '1' and rst = '0' then
      uniform(s1, s2, u);
      if u * 100.0 < real(TRAFFIC_PCT) then
        pick_addr(s1, s2, tr_lo, a);
        tw_addr  <= std_logic_vector(to_unsigned(a, 20));
        tw_data  <= axi_mem.rget(a);
        tw_valid <= '1';
      end if;
    end if;
  end process;

  ---------------------------------------------------------------------------
  -- traffic: reader with data check
  ---------------------------------------------------------------------------
  p_tr : process
    variable s1 : positive := SEED + 503;
    variable s2 : positive := 29;
    variable u  : real;
    variable a  : natural;
    variable taken : boolean;
    type qv_t is array (0 to 255) of std_logic_vector(31 downto 0);
    variable q  : qv_t;
    variable qh, qn : natural := 0;
    variable n, errs : natural := 0;
    variable pend_v : std_logic_vector(31 downto 0);
    variable m  : line;
  begin
    wait until rising_edge(clk);
    if r_rvalid(2) = '1' then
      if qn = 0 then
        errs := errs + 1;
        report "traffic reader: response without a request" severity error;
      else
        if m_rdata /= q(qh) then
          errs := errs + 1;
          if errs <= 10 then
            write(m, string'("ERROR traffic reader: data ") & to_hstring(m_rdata) & string'(" expected ") & to_hstring(q(qh)));
            writeline(output, m);
          end if;
        end if;
        qh := (qh + 1) mod 256;
        qn := qn - 1;
        n := n + 1;
      end if;
    end if;
    taken := tr_valid = '1' and r_ready(2) = '1';
    if taken then
      tr_valid <= '0';
      q((qh + qn) mod 256) := pend_v;
      qn := qn + 1;
    end if;
    if (tr_valid = '0' or taken) and traffic_on = '1' and rst = '0' and qn < 100 then
      uniform(s1, s2, u);
      if u * 100.0 < real(TRAFFIC_PCT) then
        pick_addr(s1, s2, tr_lo, a);
        tr_addr  <= std_logic_vector(to_unsigned(a, 20));
        tr_valid <= '1';
        -- the reference value is fixed while the traffic runs
        pend_v := axi_mem.rget(a);
      end if;
    end if;
    tr_n   <= n;
    tr_err <= errs;
    tr_out <= qn;
  end process;

  ---------------------------------------------------------------------------
  -- main process
  ---------------------------------------------------------------------------
  main : process
    file f : text open read_mode is VECTORS;
    type int_arr_t is array (natural range <>) of integer;
    type int_ptr_t is access int_arr_t;
    type bool_ptr_t is access boolean_vector;
    variable mem    : int_ptr_t := new int_arr_t(0 to MEM_WORDS - 1);
    variable newf   : bool_ptr_t := new boolean_vector(0 to MEM_WORDS - 1);
    variable pix    : int_ptr_t := new int_arr_t(0 to MAX_PIX - 1);
    variable pixp   : int_ptr_t := new int_arr_t(0 to MAX_PIX - 1);   -- pixels of the last complete frame
    variable pp_ok  : boolean := false;     -- the front buffer holds the frame of pixp
    variable pp_w, pp_h, pp_buf : natural := 0;
    variable dcnt_exp : natural := 0;       -- expected o_drop_cnt
    variable ovr0, ovb0, n_ovr, n_ovb, tot_ovr : natural := 0;
    variable old_l  : int_ptr_t := new int_arr_t(0 to MEM_WORDS - 1);
    variable new_l  : int_ptr_t := new int_arr_t(0 to MEM_WORDS - 1);
    variable nold, nnew : natural := 0;
    variable l      : line;
    variable pos    : integer;
    variable v, a, d : unsigned(63 downto 0);
    variable pmode, smode2, fb1, fb2, d1, d2 : std_logic_vector(63 downto 0);
    variable e_tv, e_pal, e_active : std_logic;
    variable e_w, e_h, nwords : natural;
    variable idx, ran, sel_cnt : natural := 0;
    variable sel, host : boolean;
    variable frames, inactive, skipped, hostf, pixels, drops, errors : natural := 0;
    variable clocks, dclocks, fclocks : natural := 0;
    variable t_acc, t_miss, t_wb, t_fill : natural := 0;
    variable b_acc, b_miss, b_wb, b_fill : natural := 0;
    variable host_words : natural := 0;
    variable front_i : natural := 1;
    variable fe     : natural;
    variable npix_in, n_done, n_drop, n_sof : natural;
    variable done_front : std_logic;
    variable done_open : natural;
    variable start_c : natural;
    variable waited : natural;
    variable lo_a   : natural;
    variable tw_n0, tr_n0 : natural := 0;
    variable tw_tot, tr_tot : natural := 0;
    variable cnt_f0 : natural := 0;
    variable fcnt_exp : natural := 0;
    variable m      : line;

    procedure tick is
    begin
      wait until rising_edge(clk);
      clocks := clocks + 1;
    end procedure;

    procedure err(msg : string) is
      variable ml : line;
    begin
      errors := errors + 1;
      fe := fe + 1;
      if errors <= 20 then
        write(ml, string'("ERROR frame ") & integer'image(idx) & string'(": ") & msg);
        writeline(output, ml);
      end if;
    end procedure;

    -- write one word through the host client (client 3 of gs_memarb)
    procedure host_write(wa : natural; wd : integer) is
      variable t : natural := 0;
    begin
      h_addr  <= std_logic_vector(to_unsigned(wa, 20));
      h_data  <= std_logic_vector(to_signed(wd, 32));
      h_valid <= '1';
      loop
        tick;
        exit when r_ready(3) = '1';
        t := t + 1;
        assert t < 100000 report "FAIL host write timeout" severity failure;
      end loop;
      host_words := host_words + 1;
    end procedure;

    -- wait until all units are quiet
    procedure wait_quiet is
      variable n : natural := 0;
      variable t : natural := 0;
    begin
      loop
        tick;
        if m_idle = '1' and f_busy = '0' and fb_open = 0 and tw_valid = '0' and tr_valid = '0'
           and tr_out = 0 and h_valid = '0' and p_busy = '0' and a_fbusy = '0' then
          n := n + 1;
        else
          n := 0;
        end if;
        exit when n >= 8;
        t := t + 1;
        assert t < 400000 report "FAIL units do not become quiet" severity failure;
      end loop;
    end procedure;

    procedure do_flush is
      variable t : natural := 0;
    begin
      a_flush <= '1';
      tick;
      a_flush <= '0';
      loop
        tick;
        exit when a_fdone = '1';
        t := t + 1;
        assert t < 400000 report "FAIL no flush done" severity failure;
      end loop;
    end procedure;

    procedure take_counters is
    begin
      t_acc  := t_acc  + to_integer(unsigned(cnt_access)) - b_acc;  b_acc  := to_integer(unsigned(cnt_access));
      t_miss := t_miss + to_integer(unsigned(cnt_miss))   - b_miss; b_miss := to_integer(unsigned(cnt_miss));
      t_wb   := t_wb   + to_integer(unsigned(cnt_wb))     - b_wb;   b_wb   := to_integer(unsigned(cnt_wb));
      t_fill := t_fill + to_integer(unsigned(cnt_fill))   - b_fill; b_fill := to_integer(unsigned(cnt_fill));
    end procedure;

    procedure compare_fb(front : natural; w : natural; h : natural; prev : boolean := false) is
      variable wfull, hfull, offx, offy, nout, rows, bad, widx : natural;
      variable e : std_logic_vector(31 downto 0);
      variable g : std_logic_vector(31 downto 0);
    begin
      wfull := w * H_REP; hfull := h * V_REP;
      if wfull >= FB_W then offx := 0; nout := FB_W; else offx := ((FB_W - wfull) / 2 / 4) * 4; nout := wfull; end if;
      if hfull >= FB_H then offy := 0; rows := FB_H; else offy := (FB_H - hfull) / 2; rows := hfull; end if;
      bad := 0;
      for y in 0 to rows - 1 loop
        for x in 0 to nout - 1 loop
          widx := front * (BUF_BYTES / 4) + (offy + y) * (CHKS / 4) + offx + x;
          if prev then
            e := x"FF" & std_logic_vector(to_unsigned(pixp((y / V_REP) * w + (x / H_REP)), 24));
          else
            e := x"FF" & std_logic_vector(to_unsigned(pix((y / V_REP) * w + (x / H_REP)), 24));
          end if;
          g := fbm.getw(widx);
          if g /= e then
            bad := bad + 1;
            if bad <= 3 then
              err("buffer pixel " & integer'image(x) & "," & integer'image(y) & " is " & to_hstring(g) & " expected " & to_hstring(e));
            end if;
          end if;
        end loop;
      end loop;
      if bad > 3 then err(integer'image(bad) & " wrong buffer pixels in total"); end if;
    end procedure;

  begin
    -- clear both arrays of the GS memory model
    for i in 0 to MEM_WORDS - 1 loop
      axi_mem.set(i, x"00000000");
      axi_mem.rset(i, x"00000000");
      newf(i) := false;
    end loop;
    for i in 1 to 4 loop wait until rising_edge(clk); end loop;
    rst <= '0';
    for i in 1 to 4 loop wait until rising_edge(clk); end loop;

    while not endfile(f) loop
      readline(f, l);
      if l'length = 0 then next; end if;
      assert l.all(1) = 'F' report "bad line: " & l.all severity failure;
      pos := 2;
      next_hex(l.all, pos, v); pmode  := std_logic_vector(v);
      next_hex(l.all, pos, v); smode2 := std_logic_vector(v);
      next_hex(l.all, pos, v); fb1    := std_logic_vector(v);
      next_hex(l.all, pos, v); fb2    := std_logic_vector(v);
      next_hex(l.all, pos, v); d1     := std_logic_vector(v);
      next_hex(l.all, pos, v); d2     := std_logic_vector(v);
      next_hex(l.all, pos, v); e_tv     := v(0);
      next_hex(l.all, pos, v); e_pal    := v(0);
      next_hex(l.all, pos, v); e_active := v(0);
      next_hex(l.all, pos, v); e_w := to_integer(v(31 downto 0));
      next_hex(l.all, pos, v); e_h := to_integer(v(31 downto 0));
      next_hex(l.all, pos, v); nwords := to_integer(v(31 downto 0));
      idx := idx + 1;
      sel := (idx >= FIRST_FRAME and idx <= LAST_FRAME and (idx - FIRST_FRAME) mod FRAME_STEP = 0)
             or (ALWAYS_FROM > 0 and idx >= ALWAYS_FROM and idx <= LAST_FRAME);
      if e_active = '1' and (e_w > MAX_W or e_w * e_h > MAX_PIX) then
        if sel then skipped := skipped + 1; end if;
        sel := false;
      end if;

      if not sel then
        for i in 1 to nwords loop readline(f, l); end loop;
        if e_active = '1' then
          for i in 1 to e_w * e_h loop readline(f, l); end loop;
        end if;
        next;
      end if;

      frames := frames + 1;
      fe := 0;
      host := HOST_EVERY /= 0 and (frames - 1) mod HOST_EVERY = 0;
      start_c := clocks;

      -- read the image into the arrays
      nnew := 0; lo_a := MEM_WORDS;
      for i in 1 to nwords loop
        readline(f, l);
        pos := 2;
        next_hex(l.all, pos, a);
        next_hex(l.all, pos, d);
        mem(to_integer(a(19 downto 0))) := to_integer(signed(d(31 downto 0)));
        new_l(nnew) := to_integer(a(19 downto 0));
        newf(to_integer(a(19 downto 0))) := true;
        if to_integer(a(19 downto 0)) < lo_a then lo_a := to_integer(a(19 downto 0)); end if;
        nnew := nnew + 1;
      end loop;
      if nnew = 0 then lo_a := 0; end if;
      if e_active = '1' then
        for i in 0 to e_w * e_h - 1 loop
          readline(f, l);
          pos := 2;
          next_hex(l.all, pos, d);
          pix(i) := to_integer(d(23 downto 0));
        end loop;
      end if;

      -- load the image into the GS memory
      wait_quiet;
      if host then
        hostf := hostf + 1;
        for i in 0 to nold - 1 loop
          if not newf(old_l(i)) then
            host_write(old_l(i), 0);
            axi_mem.rset(old_l(i), x"00000000");
          end if;
        end loop;
        for i in 0 to nnew - 1 loop
          host_write(new_l(i), mem(new_l(i)));
          axi_mem.rset(new_l(i), std_logic_vector(to_signed(mem(new_l(i)), 32)));
        end loop;
        h_valid <= '0';
        tick;
        if not SKIP_FLUSH then do_flush; end if;
        wait_quiet;
        if axi_mem.count_diff /= 0 then
          err("DDR differs from the image after the host writes: " & integer'image(axi_mem.count_diff) &
              " words, first at " & integer'image(axi_mem.first_diff));
        end if;
      else
        take_counters;
        rst <= '1';
        for i in 1 to 4 loop tick; end loop;
        rst <= '0';
        for i in 1 to 4 loop tick; end loop;
        b_acc := 0; b_miss := 0; b_wb := 0; b_fill := 0;
        front_i := 1;
        fcnt_exp := 0;
        dcnt_exp := 0;
        pp_ok := pp_ok and pp_buf = 1;      -- the front buffer is buffer 1 after the reset
        for i in 0 to nold - 1 loop
          axi_mem.set(old_l(i), x"00000000");
          axi_mem.rset(old_l(i), x"00000000");
        end loop;
        for i in 0 to nnew - 1 loop
          axi_mem.set(new_l(i), std_logic_vector(to_signed(mem(new_l(i)), 32)));
          axi_mem.rset(new_l(i), std_logic_vector(to_signed(mem(new_l(i)), 32)));
        end loop;
      end if;
      -- the image is the old image of the next frame
      for i in 0 to nnew - 1 loop
        old_l(i) := new_l(i);
        newf(new_l(i)) := false;
      end loop;
      nold := nnew;
      fclocks := fclocks + clocks - start_c;

      -- expected rectangle of the picture in the frame buffer
      if e_active = '1' then
        if e_w * H_REP >= FB_W then exp_x0 <= 0; exp_w <= FB_W; else exp_x0 <= ((FB_W - e_w * H_REP) / 2 / 4) * 4; exp_w <= e_w * H_REP; end if;
        if e_h * V_REP >= FB_H then exp_y0 <= 0; exp_h <= FB_H; else exp_y0 <= (FB_H - e_h * V_REP) / 2; exp_h <= e_h * V_REP; end if;
      end if;
      exp_back <= 1 - front_i;
      exp_on   <= '1';
      tr_lo    <= lo_a;
      if TRAFFIC_PCT > 0 then traffic_on <= '1'; end if;

      -- start of the display
      ovr0 := ovr_n; ovb0 := ovr_bad;
      start_c := clocks;
      p_pmode <= pmode; p_smode2 <= smode2; p_fb1 <= fb1; p_fb2 <= fb2;
      p_d1 <= d1; p_d2 <= d2; p_tv <= e_tv; p_pal <= e_pal;
      p_start <= '1';
      tick;
      p_start <= '0';
      p_pmode <= (others => 'X'); p_smode2 <= (others => 'X'); p_fb1 <= (others => 'X'); p_fb2 <= (others => 'X');
      p_d1 <= (others => 'X'); p_d2 <= (others => 'X'); p_tv <= 'X'; p_pal <= 'X';
      tick;

      npix_in := 0; n_done := 0; n_drop := 0; n_sof := 0; waited := 0;
      done_front := '0'; done_open := 0;
      loop
        if f_valid = '1' and f_ready = '1' then npix_in := npix_in + 1; end if;
        if f_valid = '1' and f_ready = '1' and f_sof = '1' then n_sof := n_sof + 1; end if;
        if f_done = '1' then n_done := n_done + 1; done_front := f_front; done_open := fb_open; end if;
        if f_drop = '1' then n_drop := n_drop + 1; end if;
        exit when p_busy = '0' and p_info = '1' and p_valid = '0';
        waited := waited + 1;
        if waited > 20000 + e_w * e_h * 200 then
          err("timeout of the display");
          assert false report "FAIL gs_disp_chain: display timeout in frame " & integer'image(idx) severity failure;
          exit;
        end if;
        tick;
      end loop;
      -- wait until fbout has written the frame
      waited := 0;
      loop
        tick;
        if f_valid = '1' and f_ready = '1' then npix_in := npix_in + 1; end if;
        if f_done = '1' then n_done := n_done + 1; done_front := f_front; done_open := fb_open; end if;
        if f_drop = '1' then n_drop := n_drop + 1; end if;
        exit when f_busy = '0' and fb_open = 0 and waited > 8;
        waited := waited + 1;
        if waited > 200000 then
          err("fbout stays busy");
          assert false report "FAIL gs_disp_chain: fbout timeout in frame " & integer'image(idx) severity failure;
          exit;
        end if;
      end loop;
      dclocks := dclocks + clocks - start_c;
      traffic_on <= '0';
      wait_quiet;
      exp_on <= '0';

      -- checks
      if p_active /= e_active and e_active = '1' then err("o_active is low"); end if;
      if e_active = '0' then
        if npix_in /= 0 or n_done /= 0 or n_drop /= 0 then err("signals of a frame without a picture"); end if;
        inactive := inactive + 1;
      else
        pixels := pixels + npix_in;
        if npix_in /= e_w * e_h then
          err("pixel count " & integer'image(npix_in) & " expected " & integer'image(e_w * e_h));
        end if;
        if n_sof /= 1 then err("number of i_sof is " & integer'image(n_sof)); end if;
        drops := drops + n_drop;
        n_ovr := ovr_n - ovr0;
        n_ovb := ovr_bad - ovb0;
        if n_ovb /= 0 then
          err("gs_fbout flagged an error frame while the line buffer was not full");
        end if;
        if n_drop > 0 then
          if e_w * H_REP > DROP_LIM then
            err("frame dropped, the width " & integer'image(e_w * H_REP) & " is above the drop limit " & integer'image(DROP_LIM));
          elsif n_drop /= 1 or n_ovr /= 1 or n_done /= 0 then
            err("a dropped frame needs one o_frame_drop, one overrun and no o_frame_done: drops " & integer'image(n_drop) &
                " overruns " & integer'image(n_ovr) & " done " & integer'image(n_done));
          else
            tot_ovr := tot_ovr + 1;
            dcnt_exp := dcnt_exp + 1;
            if (f_front = '1') /= (front_i = 1) then err("o_front changed in a dropped frame"); end if;
            if pp_ok then compare_fb(front_i, pp_w, pp_h, true); end if;
            write(m, string'("note frame ") & integer'image(idx) & string'(" ") & integer'image(e_w) & string'("x") & integer'image(e_h) &
                  string'(": line buffer overrun, frame dropped (accepted)"));
            writeline(output, m);
          end if;
        elsif n_ovr /= 0 then
          err("gs_fbout flagged an error frame without o_frame_drop");
        else
          if n_done /= 1 then
            err("number of o_frame_done is " & integer'image(n_done));
          else
            if (done_front = '1') /= (front_i = 0) then
              err("o_front did not change to the back buffer");
            end if;
            if done_open /= 0 then err("o_frame_done before all write responses"); end if;
            compare_fb(1 - front_i, e_w, e_h);
            front_i := 1 - front_i;
            fcnt_exp := fcnt_exp + 1;
            for i in 0 to e_w * e_h - 1 loop pixp(i) := pix(i); end loop;
            pp_w := e_w; pp_h := e_h; pp_buf := front_i; pp_ok := true;
          end if;
        end if;
        if fb_err /= 0 then err("frame buffer slave has " & integer'image(fb_err) & " errors"); end if;
      end if;
      if m_err = '1' then err("o_axi_err of gs_mem"); end if;
      if a_err = '1' then err("o_err of gs_memarb"); end if;
      if tr_err /= 0 then err("traffic reader has " & integer'image(tr_err) & " errors"); end if;
      if to_integer(unsigned(f_fcnt)) /= fcnt_exp then
        err("o_frame_cnt is " & integer'image(to_integer(unsigned(f_fcnt))) & " expected " & integer'image(fcnt_exp));
      end if;
      if to_integer(unsigned(f_dcnt)) /= dcnt_exp then
        err("o_drop_cnt is " & integer'image(to_integer(unsigned(f_dcnt))) & " expected " & integer'image(dcnt_exp));
      end if;
      if VERBOSE > 0 or idx >= ALWAYS_FROM then
        write(m, string'("frame ") & integer'image(idx) & string'(" ") & integer'image(e_w) & string'("x") & integer'image(e_h) &
              string'(" words ") & integer'image(nwords) & string'(" ") & string'(sel_mode(host)) &
              string'(" display clocks ") & integer'image(clocks - start_c) & string'(" drops ") & integer'image(n_drop));
        writeline(output, m);
      end if;
      assert fe = 0 report "FAIL gs_disp_chain: " & integer'image(fe) & " errors in frame " & integer'image(idx) severity failure;
    end loop;

    take_counters;
    tw_tot := tw_n; tr_tot := tr_n;
    report integer'image(frames) & " frames (" & integer'image(inactive) & " without picture, " & integer'image(skipped) &
           " skipped, " & integer'image(hostf) & " with host writes), " & integer'image(pixels) & " pixels, " &
           integer'image(errors) & " errors, " & integer'image(drops) & " drops, " & integer'image(clocks) & " clocks, " &
           integer'image(dclocks) & " display clocks, " & integer'image(stall_clk) & " stall clocks, " & integer'image(host_words) & " host words, " &
           integer'image(fb_bursts) & " fb bursts, traffic " & integer'image(tw_tot) & " writes " & integer'image(tr_tot) &
           " reads, cache access " & integer'image(t_acc) & " miss " & integer'image(t_miss) &
           " writeback " & integer'image(t_wb) & " fill " & integer'image(t_fill);
    assert tot_ovr = drops report "FAIL gs_disp_chain: " & integer'image(drops) & " drops, " & integer'image(tot_ovr) &
           " with a full line buffer" severity failure;
    assert errors = 0 and frames > 0 report "FAIL" severity failure;
    report "PASS gs_disp_chain";
    finish;
  end process main;

end architecture sim;
