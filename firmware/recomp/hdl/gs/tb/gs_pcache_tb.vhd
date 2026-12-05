-------------------------------------------------------------------------------
-- Title      : Testbench of gs_pcache (on-chip GS memory) with an AXI4 memory model
-- File       : gs_pcache_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- License    : MIT
-- Created    : 2026-11-08
-------------------------------------------------------------------------------
-- Description:
-- Tests gs_pcache with axi_mem_model (random latency, random ready and valid
-- gaps). The DDR model starts with a pattern (backing store). The testbench
-- keeps a reference array of 4 MiB. It updates the reference at each write
-- request and takes the expected read data from the reference at each read
-- request. A checker compares every read data in order.
-- Host read path: after a flush, the DDR model must be equal to the reference
-- in all 2**20 words (the host reads the DDR region after MEM_CTRL FLUSH).
-- Tests:
--   T0  a write and a read right after the reset (miss of page 0, fill).
--   T1  hazards: random reads and writes (random byte and nibble enables) to a
--       pool of 8 words in 2 pages, back to back (write history, read after write).
--   T2  PSMT4 pattern: 8 nibble writes to one word back to back, a read at once.
--   T3  more pages than frames: random accesses with locality to NP_HOT pages
--       (dirty victims, CLOCK, write-back and fill at the same time).
--   T4  flush and compare of all words (host read path). A second flush must
--       write nothing.
--   T5  a flush at once after a request, a second flush pulse during a flush
--       (two done pulses), requests that wait during the flush.
--   T6  a stream of full-word zero writes over 1.5 times the frames (the memory
--       clear of gs_top), flush, compare.
--   T7  AXI errors: SLVERR in a read beat and in a write response. o_axi_err is
--       sticky, a clear pulse clears it, an error in the clock of the clear wins.
--   T8  a reset with dirty frames: the writes are lost, reads give the DDR data.
--   T5b two flush pulses in two clocks one after the other: two done pulses.
--   T5c a flush pulse in the clock of a request handshake, the next request is
--       valid at once: the unit takes it after o_flush_done.
--   T9  latency and rate of hits: 512 reads back to back in a page that is on
--       chip. Each read must take 2 + RD_PIPE clocks, o_ready must stay '1'.
--   T10 a dirty victim frame gets a clean page: the next flush writes nothing.
--   T11 the write lane and the second write lane together with the client port.
--   T12 (generic LINE, needs NB = 4) the line lane together with the client port and the write lane. Each line
--       word without a write after the line request must be the reference word at the line request. A line
--       request for a page that is not on chip must give o_ln_miss.
-- Checks in all tests: cnt_access = requests taken, AXI read bytes = 8192 x
-- cnt_fill, AXI write bytes = 8192 x cnt_wb, o_idle is '0' while an AXI burst is
-- open, no request is taken from the flush request to o_flush_done (a pulse during
-- a flush extends this time to the next done pulse), no AXI burst is open at
-- o_flush_done, each read takes at least 2 + RD_PIPE clocks.
-- The unit has C_BASE /= 0. The testbench subtracts it before the model.
-- Generic SCALE changes the length of the tests in percent.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use std.textio.all;
use work.axi_mem_pkg.all;
use work.axi_mem_store.all;

entity gs_pcache_tb is
  generic (
    SEED        : positive := 1;
    MAX_LAT     : natural  := 12;
    GAP_PCT     : natural  := 30;
    NU          : natural  := 4;
    NBR         : natural  := 2;
    NB          : positive := 2;
    RD_PIPE     : natural  := 1;
    NP_HOT      : positive := 16;    -- pages of T3
    SCALE       : natural  := 100;
    W_DELAY     : natural  := 16;
    W_BEFORE_AW : boolean  := false;
    LINE        : boolean  := false
  );
end entity gs_pcache_tb;

architecture sim of gs_pcache_tb is

  constant LAT : natural := 2 + RD_PIPE;                       -- read latency of a hit

  signal clk : std_logic := '0';
  signal rst : std_logic := '1';

  signal i_valid  : std_logic := '0';
  signal o_ready  : std_logic;
  signal i_we     : std_logic := '0';
  signal i_addr   : std_logic_vector(19 downto 0) := (others => '0');
  signal i_wdata  : std_logic_vector(31 downto 0) := (others => '0');
  signal i_be     : std_logic_vector(3 downto 0) := (others => '1');
  signal i_nmask  : std_logic_vector(7 downto 0) := (others => '1');
  signal o_rvalid : std_logic;
  signal o_rdata  : std_logic_vector(31 downto 0);
  signal i_flush  : std_logic := '0';
  signal o_fdone  : std_logic;
  signal o_idle   : std_logic;
  signal o_err    : std_logic;
  signal cnt_access, cnt_miss, cnt_wb, cnt_fill : std_logic_vector(31 downto 0);

  signal araddr, awaddr : std_logic_vector(31 downto 0);
  signal arlen, awlen   : std_logic_vector(7 downto 0);
  signal arsize, awsize : std_logic_vector(2 downto 0);
  signal arburst, awburst : std_logic_vector(1 downto 0);
  signal arvalid, arready, rvalid, rready, rlast : std_logic;
  signal rdata  : std_logic_vector(127 downto 0);
  signal rresp, rresp_m  : std_logic_vector(1 downto 0);
  signal awvalid, awready, wvalid, wready, wlast, bvalid, bready : std_logic;
  signal wdata  : std_logic_vector(127 downto 0);
  signal wstrb  : std_logic_vector(15 downto 0);
  signal bresp, bresp_m  : std_logic_vector(1 downto 0);
  signal rd_bytes, wr_bytes, wr_sbytes : natural;

  constant C_BASE_TB : std_logic_vector(31 downto 0) := x"40000F00";
  signal araddr_m, awaddr_m : std_logic_vector(31 downto 0);

  -- error injection: the response with the number idx (counted from cnt_clr) is not OKAY
  signal inj_r_en, inj_b_en : std_logic := '0';
  signal inj_r_idx, inj_b_idx : natural := 0;
  signal r_cnt, b_cnt : natural := 0;
  signal cnt_clr : std_logic := '0';
  signal i_err_clr, err_clr_t, err_co : std_logic := '0';

  signal cyc : natural := 0;
  signal i_w1_valid : std_logic := '0';
  signal i_w1_addr  : std_logic_vector(19 downto 0) := (others => '0');
  signal i_w1_wdata : std_logic_vector(31 downto 0) := (others => '0');
  signal i_w1_be    : std_logic_vector(3 downto 0) := (others => '0');
  signal i_w1_nmask : std_logic_vector(7 downto 0) := (others => '0');
  signal o_w1_ready : std_logic;
  signal i_w2_req   : std_logic := '0';
  signal i_w2_valid : std_logic := '0';
  signal i_w2_addr  : std_logic_vector(19 downto 0) := (others => '0');
  signal i_w2_wdata : std_logic_vector(31 downto 0) := (others => '0');
  signal i_w2_be    : std_logic_vector(3 downto 0) := (others => '0');
  signal i_w2_nmask : std_logic_vector(7 downto 0) := (others => '0');
  signal o_w2_ready : std_logic;
  shared variable rg : rng_t;

  type fifo_t is protected
    procedure push (v : std_logic_vector(31 downto 0));
    impure function pop return std_logic_vector;
    impure function count return natural;
  end protected fifo_t;

  type fifo_t is protected body
    type arr_t is array (0 to 1023) of std_logic_vector(31 downto 0);
    variable a : arr_t;
    variable hd, tl, n : natural := 0;
    procedure push (v : std_logic_vector(31 downto 0)) is
    begin
      assert n < 1024 report "fifo overflow" severity failure;
      a(tl) := v; tl := (tl + 1) mod 1024; n := n + 1;
    end procedure;
    impure function pop return std_logic_vector is
      variable r : std_logic_vector(31 downto 0);
    begin
      assert n > 0 report "unexpected read data (fifo empty)" severity failure;
      r := a(hd); hd := (hd + 1) mod 1024; n := n - 1;
      return r;
    end function;
    impure function count return natural is
    begin
      return n;
    end function;
  end protected body fifo_t;

  -- number of writes of each word (the line check uses only the words without a write after the request)
  type wc_t is protected
    procedure inc (a : natural);
    impure function get (a : natural) return natural;
  end protected wc_t;
  type wc_t is protected body
    type arr_t is array (0 to 2 ** 20 - 1) of natural;
    type arr_p is access arr_t;
    variable m : arr_p := new arr_t'(others => 0);
    procedure inc (a : natural) is
    begin
      m(a) := m(a) + 1;
    end procedure;
    impure function get (a : natural) return natural is
    begin
      return m(a);
    end function;
  end protected body wc_t;
  shared variable wc : wc_t;
  signal i_ln_valid : std_logic := '0';
  signal i_ln_addr  : std_logic_vector(19 downto 0) := (others => '0');
  signal o_ln_ready, o_ln_rvalid, o_ln_miss : std_logic;
  signal o_ln_data  : std_logic_vector(511 downto 0);
  signal ln_run     : std_logic := '0';
  signal ln_ok, ln_strict, ln_missed, ln_fast : natural := 0;

  shared variable expq : fifo_t;    -- expected read data
  shared variable takq : fifo_t;    -- clock number of each read handshake
  signal n_reads  : natural := 0;
  signal n_fdone  : natural := 0;
  signal lat_min, lat_max : natural := 0;
  signal lat_clr  : std_logic := '0';

begin

  clk <= not clk after 5 ns;
  cyc <= cyc + 1 when rising_edge(clk);

  araddr_m <= std_logic_vector(unsigned(araddr) - unsigned(C_BASE_TB));
  awaddr_m <= std_logic_vector(unsigned(awaddr) - unsigned(C_BASE_TB));
  rresp <= "10" when (inj_r_en = '1' and rvalid = '1' and r_cnt = inj_r_idx) else rresp_m;
  bresp <= "10" when (inj_b_en = '1' and bvalid = '1' and b_cnt = inj_b_idx) else bresp_m;
  i_err_clr <= err_clr_t or (err_co and ((rvalid and rready and (rresp(1) or rresp(0))) or
                                         (bvalid and bready and (bresp(1) or bresp(0)))));

  dut : entity work.gs_pcache
    generic map (NU => NU, NBR => NBR, NB => NB, RD_PIPE => RD_PIPE, C_BASE => C_BASE_TB, LINE => LINE)
    port map (
      clk => clk, rst => rst,
      i_ln_valid => i_ln_valid, i_ln_addr => i_ln_addr, o_ln_ready => o_ln_ready, o_ln_rvalid => o_ln_rvalid,
      o_ln_miss => o_ln_miss, o_ln_data => o_ln_data,
      i_valid => i_valid, o_ready => o_ready, i_we => i_we, i_addr => i_addr,
      i_wdata => i_wdata, i_be => i_be, i_nmask => i_nmask,
      o_rvalid => o_rvalid, o_rdata => o_rdata,
      i_w1_valid => i_w1_valid, i_w1_addr => i_w1_addr, i_w1_wdata => i_w1_wdata, i_w1_be => i_w1_be,
      i_w1_nmask => i_w1_nmask, o_w1_ready => o_w1_ready,
      i_w2_req => i_w2_req, i_w2_valid => i_w2_valid, i_w2_addr => i_w2_addr, i_w2_wdata => i_w2_wdata,
      i_w2_be => i_w2_be, i_w2_nmask => i_w2_nmask, o_w2_ready => o_w2_ready,
      i_flush => i_flush, o_flush_done => o_fdone, o_idle => o_idle, o_axi_err => o_err,
      i_err_clr => i_err_clr,
      o_cnt_access => cnt_access, o_cnt_miss => cnt_miss, o_cnt_wb => cnt_wb, o_cnt_fill => cnt_fill,
      o_axi_araddr => araddr, o_axi_arlen => arlen, o_axi_arsize => arsize, o_axi_arburst => arburst,
      o_axi_arvalid => arvalid, i_axi_arready => arready,
      i_axi_rdata => rdata, i_axi_rresp => rresp, i_axi_rlast => rlast, i_axi_rvalid => rvalid,
      o_axi_rready => rready,
      o_axi_awaddr => awaddr, o_axi_awlen => awlen, o_axi_awsize => awsize, o_axi_awburst => awburst,
      o_axi_awvalid => awvalid, i_axi_awready => awready,
      o_axi_wdata => wdata, o_axi_wstrb => wstrb, o_axi_wlast => wlast, o_axi_wvalid => wvalid,
      i_axi_wready => wready,
      i_axi_bresp => bresp, i_axi_bvalid => bvalid, o_axi_bready => bready);

  mdl : entity work.axi_mem_model
    generic map (SEED => SEED, MAX_LAT => MAX_LAT, GAP_PCT => GAP_PCT, W_DELAY => W_DELAY, W_BEFORE_AW => W_BEFORE_AW)
    port map (
      clk => clk,
      i_axi_araddr => araddr_m, i_axi_arlen => arlen, i_axi_arsize => arsize, i_axi_arburst => arburst,
      i_axi_arvalid => arvalid, o_axi_arready => arready,
      o_axi_rdata => rdata, o_axi_rresp => rresp_m, o_axi_rlast => rlast, o_axi_rvalid => rvalid,
      i_axi_rready => rready,
      i_axi_awaddr => awaddr_m, i_axi_awlen => awlen, i_axi_awsize => awsize, i_axi_awburst => awburst,
      i_axi_awvalid => awvalid, o_axi_awready => awready,
      i_axi_wdata => wdata, i_axi_wstrb => wstrb, i_axi_wlast => wlast, i_axi_wvalid => wvalid,
      o_axi_wready => wready, o_axi_bresp => bresp_m, o_axi_bvalid => bvalid, i_axi_bready => bready,
      o_rd_bytes => rd_bytes, o_wr_bytes => wr_bytes, o_wr_strb_bytes => wr_sbytes);

  -- line lane: requests with random gaps while ln_run = '1', check of each response
  p_line : process
    variable rs : unsigned(31 downto 0) := x"0BADF00D";
    impure function rnd (n : natural) return natural is
    begin
      rs := rs xor shift_left(rs, 13);
      rs := rs xor shift_right(rs, 17);
      rs := rs xor shift_left(rs, 5);
      return to_integer(rs(n - 1 downto 0));
    end function;
    type snap_t is array (0 to 15) of std_logic_vector(31 downto 0);
    type cnt_t is array (0 to 15) of natural;
    variable snap : snap_t;
    variable cnt  : cnt_t;
    variable la, c0, tmo : natural;
    variable ns : natural := 0;
  begin
    wait until rising_edge(clk);
    if ln_run = '1' then
      for g in 1 to rnd(3) loop
        wait until rising_edge(clk);
      end loop;
      -- the lines of the words of T12 (words 0 to 63 of the pages 40 to 42), other lines of these pages, and
      -- sometimes a page that is not on chip
      la := (40 + rnd(2) mod 3) * 128 + rnd(2);
      if rnd(3) = 0 then la := (40 + rnd(2) mod 3) * 128 + rnd(7); end if;
      if rnd(6) = 0 then la := (300 + rnd(4)) * 128 + rnd(7); end if;
      i_ln_valid <= '1';
      i_ln_addr  <= std_logic_vector(to_unsigned(la * 16 + rnd(4), 20));
      loop
        wait until rising_edge(clk);
        exit when o_ln_ready = '1';
      end loop;
      i_ln_valid <= '0';
      c0 := cyc;
      for k in 0 to 15 loop
        snap(k) := axi_mem.rget(la * 16 + k);
        cnt(k)  := wc.get(la * 16 + k);
      end loop;
      tmo := 0;
      loop
        wait until rising_edge(clk);
        exit when o_ln_rvalid = '1' or o_ln_miss = '1';
        tmo := tmo + 1;
        assert tmo < 400000 report "T12: no response of the line lane" severity failure;
      end loop;
      assert not (o_ln_rvalid = '1' and o_ln_miss = '1') report "T12: line data and miss in one clock" severity failure;
      if o_ln_miss = '1' then
        ln_missed <= ln_missed + 1;
      else
        assert la / 128 < 300 report "T12: line data of a page that is not on chip" severity failure;
        ln_ok <= ln_ok + 1;
        if cyc - c0 <= 5 + RD_PIPE then ln_fast <= ln_fast + 1; end if;
        for k in 0 to 15 loop
          if wc.get(la * 16 + k) = cnt(k) then
            ns := ns + 1;
            assert o_ln_data(32 * k + 31 downto 32 * k) = snap(k)
              report "LINE DATA ERROR: line " & integer'image(la) & " word " & integer'image(k) & " got " &
                     to_hstring(o_ln_data(32 * k + 31 downto 32 * k)) & " expected " & to_hstring(snap(k))
              severity failure;
          end if;
        end loop;
        ln_strict <= ns;
      end if;
    end if;
  end process;

  -- checker: every read data in order against the reference at the request, and the latency
  p_check : process (clk)
    variable e : std_logic_vector(31 downto 0);
    variable l : natural;
  begin
    if rising_edge(clk) then
      if o_fdone = '1' then
        n_fdone <= n_fdone + 1;
      end if;
      if i_valid = '1' and o_ready = '1' and i_we = '0' then
        takq.push(std_logic_vector(to_unsigned(cyc, 32)));
      end if;
      if lat_clr = '1' then
        lat_min <= natural'high;
        lat_max <= 0;
      end if;
      if o_rvalid = '1' then
        e := expq.pop;
        -- the checker samples o_rvalid one edge after the edge that sets it
        l := cyc - to_integer(unsigned(takq.pop)) - 1;
        n_reads <= n_reads + 1;
        assert l >= LAT report "read latency " & integer'image(l) & " is smaller than " & integer'image(LAT) severity failure;
        if lat_clr = '0' then
          if l < lat_min then lat_min <= l; end if;
          if l > lat_max then lat_max <= l; end if;
        end if;
        if o_rdata /= e then
          report "READ DATA ERROR: got " & to_hstring(o_rdata) & " expected " & to_hstring(e)
            severity failure;
        end if;
      end if;
    end if;
  end process;

  p_rcnt : process (clk)
  begin
    if rising_edge(clk) then
      if cnt_clr = '1' then
        r_cnt <= 0; b_cnt <= 0;
      else
        if rvalid = '1' and rready = '1' then r_cnt <= r_cnt + 1; end if;
        if bvalid = '1' and bready = '1' then b_cnt <= b_cnt + 1; end if;
      end if;
    end if;
  end process;

  -- monitor: counters, o_idle and the flush window
  p_mon : process (clk)
    variable wb_out  : integer := 0;
    variable rd_out  : integer := 0;
    variable fl_open : boolean := false;
    variable fl_more : boolean := false;     -- a flush pulse during a flush: one more done pulse
  begin
    if rising_edge(clk) then
      if rst = '0' then
        assert unsigned(cnt_miss) <= unsigned(cnt_access) report "cnt_miss is larger than cnt_access" severity failure;
        assert unsigned(cnt_fill) <= unsigned(cnt_miss) report "cnt_fill is larger than cnt_miss" severity failure;
        if wb_out > 0 or awvalid = '1' or wvalid = '1' or rd_out > 0 or arvalid = '1' then
          assert o_idle = '0' report "o_idle is 1 while an AXI burst is open" severity failure;
        end if;
        if o_fdone = '1' then
          assert wb_out = 0 and rd_out = 0 report "o_flush_done with an open AXI burst" severity failure;
        end if;
        if fl_open then
          assert not (i_valid = '1' and o_ready = '1') report "a request is taken during a flush" severity failure;
          if o_fdone = '0' then
            assert o_idle = '0' report "o_idle is 1 during a flush" severity failure;
          end if;
        end if;
        -- the write strobes are all '1' (a frame is written as a whole)
        if wvalid = '1' then
          assert wstrb = x"FFFF" report "write strobe is not all ones" severity failure;
        end if;
      end if;
      if awvalid = '1' and awready = '1' then wb_out := wb_out + 1; end if;
      if bvalid = '1' and bready = '1' then wb_out := wb_out - 1; end if;
      if arvalid = '1' and arready = '1' then rd_out := rd_out + 1; end if;
      if rvalid = '1' and rready = '1' and rlast = '1' then rd_out := rd_out - 1; end if;
      if fl_open and o_fdone = '1' then
        if fl_more then fl_more := false; else fl_open := false; end if;
      end if;
      if i_flush = '1' then
        if fl_open then fl_more := true; else fl_open := true; end if;
      end if;
      if rst = '1' then
        wb_out := 0; rd_out := 0; fl_open := false; fl_more := false;
      end if;
    end if;
  end process;

  p_main : process
    procedure ref_write (a : natural; d : std_logic_vector(31 downto 0);
                         be : std_logic_vector(3 downto 0); nm : std_logic_vector(7 downto 0)) is
      variable o : std_logic_vector(31 downto 0);
    begin
      o := axi_mem.rget(a);
      for n in 0 to 7 loop
        if be(n / 2) = '1' and nm(n) = '1' then
          o(4 * n + 3 downto 4 * n) := d(4 * n + 3 downto 4 * n);
        end if;
      end loop;
      axi_mem.rset(a, o);
      wc.inc(a);
    end procedure;

    variable tmo : natural;
    variable n_acc : natural := 0;
    variable rb_base, wb_base : natural := 0;
    variable takes : natural := 0;

    procedure acc (we : std_logic; a : natural; d : std_logic_vector(31 downto 0);
                   be : std_logic_vector(3 downto 0); nm : std_logic_vector(7 downto 0)) is
    begin
      if we = '1' then
        ref_write(a, d, be, nm);
      else
        expq.push(axi_mem.rget(a));
      end if;
      i_valid <= '1'; i_we <= we; i_addr <= std_logic_vector(to_unsigned(a, 20));
      i_wdata <= d; i_be <= be; i_nmask <= nm;
      tmo := 0;
      loop
        wait until rising_edge(clk);
        exit when o_ready = '1';
        tmo := tmo + 1;
        assert tmo < 400000 report "timeout: o_ready stays low" severity failure;
      end loop;
      i_valid <= '0';
      n_acc := n_acc + 1;
    end procedure;

    procedure rd (a : natural) is
    begin
      acc('0', a, x"00000000", "1111", x"FF");
    end procedure;

    procedure wr (a : natural; d : std_logic_vector(31 downto 0)) is
    begin
      acc('1', a, d, "1111", x"FF");
    end procedure;

    procedure idle (n : natural) is
    begin
      for i in 1 to n loop
        wait until rising_edge(clk);
      end loop;
    end procedure;

    procedure drain is
    begin
      tmo := 0;
      loop
        wait until rising_edge(clk);
        exit when expq.count = 0 and o_idle = '1' and o_rvalid = '0';
        tmo := tmo + 1;
        assert tmo < 400000 report "timeout: unit does not become idle" severity failure;
      end loop;
      idle(3);
    end procedure;

    procedure flush is
    begin
      i_flush <= '1';
      wait until rising_edge(clk);
      i_flush <= '0';
      tmo := 0;
      loop
        wait until rising_edge(clk);
        exit when o_fdone = '1';
        tmo := tmo + 1;
        assert tmo < 2000000 report "timeout: no flush done" severity failure;
      end loop;
      idle(2);
    end procedure;

    procedure compare_mem (name : string) is
      variable bad : natural;
      variable f   : integer;
    begin
      bad := axi_mem.count_diff;
      if bad > 0 then
        f := axi_mem.first_diff;
        report name & ": first mismatch at word " & integer'image(f) & " DDR " &
          to_hstring(axi_mem.get(f)) & " reference " & to_hstring(axi_mem.rget(f)) severity error;
      end if;
      assert bad = 0 report name & ": " & integer'image(bad) & " words differ" severity failure;
      report name & ": DDR region = reference (" & integer'image(2 ** 20) & " words)" severity note;
    end procedure;

    -- AXI bytes = 8192 x pages, cnt_access = requests
    procedure check_counts (name : string) is
    begin
      assert to_integer(unsigned(cnt_access)) = n_acc
        report name & ": cnt_access " & integer'image(to_integer(unsigned(cnt_access))) & " /= requests " &
               integer'image(n_acc) severity failure;
      assert rd_bytes - rb_base = 8192 * to_integer(unsigned(cnt_fill))
        report name & ": AXI read bytes /= 8192 x cnt_fill" severity failure;
      assert wr_bytes - wb_base = 8192 * to_integer(unsigned(cnt_wb))
        report name & ": AXI write bytes /= 8192 x cnt_wb" severity failure;
    end procedure;

    procedure do_reset is
    begin
      rst <= '1';
      idle(4);
      rst <= '0';
      idle(2);
      n_acc := 0;
      rb_base := rd_bytes;
      wb_base := wr_bytes;
    end procedure;

    procedure stat (name : string; c0 : natural) is
    begin
      report name & ": " & integer'image(cyc - c0) & " clocks, requests " & integer'image(to_integer(unsigned(cnt_access))) &
        ", page misses " & integer'image(to_integer(unsigned(cnt_miss))) & ", write-backs " &
        integer'image(to_integer(unsigned(cnt_wb))) & ", fills " & integer'image(to_integer(unsigned(cnt_fill))) severity note;
    end procedure;

    variable rs : unsigned(31 downto 0) := x"1234ABCD";
    variable wp : natural := 0;
    variable wp2 : natural := 0;
    variable n2 : natural := 0;

    -- xorshift: n pseudo-random bits (n <= 32)
    impure function rnd_slv (n : natural) return std_logic_vector is
    begin
      rs := rs xor shift_left(rs, 13);
      rs := rs xor shift_right(rs, 17);
      rs := rs xor shift_left(rs, 5);
      return std_logic_vector(rs(n - 1 downto 0));
    end function;

    variable nf    : natural;
    variable a, pg : natural;
    variable d     : std_logic_vector(31 downto 0);
    variable be    : std_logic_vector(3 downto 0);
    variable nm    : std_logic_vector(7 downto 0);
    variable c0    : natural;
    variable n     : natural;
    variable wb0   : natural;
    variable wr0   : natural;
    type pool_t is array (0 to 7) of natural;
    variable pool  : pool_t;
    variable ok    : boolean;
  begin
    rg.init(SEED, 7);
    nf := NU + NBR;
    axi_mem.fill_pattern(SEED);
    lat_clr <= '1';
    do_reset;
    lat_clr <= '0';
    assert o_ready = '1' report "o_ready is 0 after the reset" severity failure;

    -- T0: a write and a read of page 0 right after the reset
    c0 := cyc;
    wr(5, x"12345678");
    rd(5);
    rd(6);
    rd(2047);
    drain;
    check_counts("T0");
    assert unsigned(cnt_miss) = 1 and unsigned(cnt_fill) = 1 report "T0: expected one miss" severity failure;
    stat("T0", c0);

    -- T1: hazards in a pool of 8 words (2 pages), back to back
    c0 := cyc;
    for i in 0 to 7 loop
      pool(i) := (i mod 2) * 2048 + 64 * 2048 + rg.nxt(4) * 2 + i / 2 * 9;
    end loop;
    for i in 1 to 6000 * SCALE / 100 loop
      a := pool(rg.nxt(8));
      if rg.nxt(2) = 0 then
        rd(a);
      else
        d := rg.word;
        be := std_logic_vector(to_unsigned(rg.nxt(16), 4));
        if rg.nxt(2) = 0 then nm := x"FF"; else nm := std_logic_vector(to_unsigned(rg.nxt(256), 8)); end if;
        acc('1', a, d, be, nm);
      end if;
    end loop;
    drain;
    check_counts("T1");
    stat("T1", c0);

    -- T2: PSMT4 pattern: 8 nibble writes to one word, then a read at once
    c0 := cyc;
    for w in 0 to 255 * SCALE / 100 loop
      a := 65 * 2048 + w * 3;
      for k in 0 to 7 loop
        nm := (others => '0');
        nm(k) := '1';
        be := (others => '0');
        be(k / 2) := '1';
        acc('1', a, rg.word, be, nm);
        if rg.nxt(4) = 0 then rd(a); end if;
      end loop;
      rd(a);
    end loop;
    drain;
    check_counts("T2");
    stat("T2", c0);

    -- T3: more pages than frames, locality bursts
    c0 := cyc;
    for b in 1 to 300 * SCALE / 100 loop
      pg := (rg.nxt(NP_HOT) * 37 + 3) mod 512;
      for i in 1 to 4 + rg.nxt(60) loop
        a := pg * 2048 + rg.nxt(2048);
        case rg.nxt(4) is
          when 0 => rd(a);
          when 1 => wr(a, rg.word);
          when 2 =>
            acc('1', a, rg.word, std_logic_vector(to_unsigned(rg.nxt(16), 4)), std_logic_vector(to_unsigned(rg.nxt(256), 8)));
          when others =>
            wr(a, rg.word); rd(a);
        end case;
      end loop;
      if rg.nxt(8) = 0 then idle(rg.nxt(40)); end if;
    end loop;
    drain;
    check_counts("T3");
    stat("T3", c0);

    -- T4: flush (host read path), compare all words, a second flush writes nothing
    c0 := cyc;
    flush;
    drain;
    check_counts("T4");
    compare_mem("T4");
    wb0 := to_integer(unsigned(cnt_wb));
    wr0 := wr_bytes;
    flush;
    drain;
    assert to_integer(unsigned(cnt_wb)) = wb0 and wr_bytes = wr0 report "T4: the second flush wrote data" severity failure;
    stat("T4", c0);

    -- T5: flush at once after a request, a second flush pulse during the flush, requests during the flush
    rd(3 * 2048);                                           -- page 3 on chip: the write below is a hit
    drain;
    c0 := cyc;
    n := n_fdone;
    wr(3 * 2048 + 1, x"CAFEBABE");
    i_flush <= '1';
    wait until rising_edge(clk);
    i_flush <= '0';
    idle(5);
    i_flush <= '1';
    wait until rising_edge(clk);
    i_flush <= '0';
    -- a request that waits for the end of the flushes
    wr(3 * 2048 + 2, x"0BADF00D");
    rd(3 * 2048 + 1);
    drain;
    tmo := 0;
    while n_fdone < n + 2 loop
      wait until rising_edge(clk);
      tmo := tmo + 1;
      assert tmo < 2000000 report "T5: no second flush done" severity failure;
    end loop;
    idle(4);
    assert n_fdone = n + 2 report "T5: expected two flush done pulses" severity failure;
    flush;
    drain;
    compare_mem("T5");
    check_counts("T5");
    stat("T5", c0);

    -- T5b: flush pulses in two clocks one after the other (the second pulse is in the clock in
    -- which the flush starts): two done pulses. A request waits during both flushes.
    wr(3 * 2048 + 5, x"5EED5EED");
    drain;
    n := n_fdone;
    i_flush <= '1';
    wait until rising_edge(clk);
    wait until rising_edge(clk);
    i_flush <= '0';
    rd(3 * 2048 + 5);
    drain;
    tmo := 0;
    while n_fdone < n + 2 loop
      wait until rising_edge(clk);
      tmo := tmo + 1;
      assert tmo < 2000000 report "T5b: no second flush done" severity failure;
    end loop;
    idle(4);
    assert n_fdone = n + 2 report "T5b: expected two flush done pulses" severity failure;
    check_counts("T5b");

    -- T5c: a flush pulse in the clock of a request handshake, the next request is valid at once.
    -- The unit must not take the next request before o_flush_done.
    n := n_fdone;
    i_flush <= '1';
    wr(3 * 2048 + 6, x"600DCAFE");                          -- taken in the clock of the pulse (a hit)
    i_flush <= '0';
    wr(3 * 2048 + 7, x"7E577E57");                          -- waits for the end of the flush
    rd(3 * 2048 + 6);
    drain;
    assert n_fdone = n + 1 report "T5c: expected one flush done pulse" severity failure;
    check_counts("T5c");

    -- T6: memory clear pattern: full-word zero writes over 1.5 times the frames
    c0 := cyc;
    for pgi in 0 to (nf * 3) / 2 loop
      for w in 0 to 2047 loop
        wr(((pgi + 100) mod 512) * 2048 + w, x"00000000");
      end loop;
    end loop;
    drain;
    flush;
    drain;
    compare_mem("T6");
    check_counts("T6");
    stat("T6", c0);

    -- T7: AXI errors (after a reset: all frames are clean after T6, page 200 is not on chip)
    do_reset;
    c0 := cyc;
    assert o_err = '0' report "T7: error flag set before the test" severity failure;
    cnt_clr <= '1'; wait until rising_edge(clk); cnt_clr <= '0';
    inj_r_en <= '1'; inj_r_idx <= 5;
    rd(200 * 2048 + 4);                                     -- page 200 is not on chip: fill
    drain;
    inj_r_en <= '0';
    assert o_err = '1' report "T7: no error flag after SLVERR in a read beat" severity failure;
    idle(3);
    assert o_err = '1' report "T7: the error flag is not sticky" severity failure;
    err_clr_t <= '1'; wait until rising_edge(clk); err_clr_t <= '0';
    wait until rising_edge(clk);
    assert o_err = '0' report "T7: the clear pulse does not clear the flag" severity failure;
    -- a write response error, with a clear pulse in the same clock (the error wins)
    cnt_clr <= '1'; wait until rising_edge(clk); cnt_clr <= '0';
    inj_b_en <= '1'; inj_b_idx <= 0; err_co <= '1';
    for w in 0 to 15 loop
      wr(200 * 2048 + w * 128, rg.word);
    end loop;
    flush;
    drain;
    inj_b_en <= '0'; err_co <= '0';
    assert o_err = '1' report "T7: an error in the clock of the clear pulse must win" severity failure;
    compare_mem("T7");
    -- the reset clears the flag
    do_reset;
    assert o_err = '0' report "T7: the reset does not clear the flag" severity failure;
    stat("T7", c0);

    -- T8: a reset with dirty frames loses the writes. After the reset the reads give the DDR data.
    c0 := cyc;
    for w in 0 to 31 loop
      wr(7 * 2048 + w * 64, rg.word);
    end loop;
    drain;
    do_reset;
    for w in 0 to 31 loop
      axi_mem.rset(7 * 2048 + w * 64, axi_mem.get(7 * 2048 + w * 64));
    end loop;
    for w in 0 to 31 loop
      rd(7 * 2048 + w * 64);
    end loop;
    drain;
    check_counts("T8");
    stat("T8", c0);

    -- T9: latency and rate of hits: 512 reads back to back in a page on chip
    rd(9 * 2048);
    drain;
    lat_clr <= '1';
    wait until rising_edge(clk);
    lat_clr <= '0';
    c0 := cyc;
    takes := n_acc;
    for w in 0 to 511 loop
      rd(9 * 2048 + w * 4 + w mod 3);
    end loop;
    assert cyc - c0 = 512 report "T9: o_ready was 0 during a stream of hits (" &
      integer'image(cyc - c0) & " clocks for 512 reads)" severity failure;
    drain;
    assert lat_min = LAT and lat_max = LAT report "T9: hit latency " & integer'image(lat_min) & " to " &
      integer'image(lat_max) & ", expected " & integer'image(LAT) severity failure;
    report "T9: 512 hits in 512 clocks, latency " & integer'image(lat_min) & " clocks" severity note;
    check_counts("T9");

    -- T10: a frame gets a clean page after the write-back of its dirty page. The frame must be clean:
    -- the next flush writes nothing. Start: all frames clean, then a reset (the hand is at frame 0).
    flush;
    drain;
    do_reset;
    c0 := cyc;
    wr(20 * 2048 + 7, x"D1D1D1D1");                         -- page 20 in frame 0, dirty
    for f in 1 to nf - 1 loop
      rd((20 + f) * 2048);                                  -- clean pages in the frames 1 to nf - 1
    end loop;
    drain;
    wb0 := to_integer(unsigned(cnt_wb));
    rd(511 * 2048 + 3);                                     -- CLOCK: all reference bits are '1', victim frame 0
    drain;
    assert to_integer(unsigned(cnt_wb)) = wb0 + 1 report "T10: the dirty victim was not written back" severity failure;
    wr0 := wr_bytes;
    flush;
    drain;
    assert to_integer(unsigned(cnt_wb)) = wb0 + 1 and wr_bytes = wr0
      report "T10: the flush wrote a frame with a clean page" severity failure;
    check_counts("T10");
    stat("T10", c0);

    -- T11: the write lane together with the client port. Few words in 3 pages give word conflicts,
    -- nibble writes need the merge, and reads of other pages give misses and evictions.
    c0 := cyc;
    n := 0;
    wait until rising_edge(clk);
    for t in 1 to 40000 loop
      if i_valid = '0' or o_ready = '1' then
        a := 40 * 2048 + to_integer(unsigned(rnd_slv(2))) mod 3 * 2048 + to_integer(unsigned(rnd_slv(6)));
        if unsigned(rnd_slv(12)) < 3 then
          a := (50 + to_integer(unsigned(rnd_slv(5)))) * 2048 + to_integer(unsigned(rnd_slv(11)));
        end if;
        i_valid <= rnd_slv(3)(0) or rnd_slv(3)(1);
        i_we    <= rnd_slv(1)(0);
        i_addr  <= std_logic_vector(to_unsigned(a, 20));
        i_wdata <= rnd_slv(32);
        i_be    <= rnd_slv(4);
        i_nmask <= rnd_slv(8);
      end if;
      -- the lane needs the same page as in the clock before: a new page after some clocks
      if unsigned(rnd_slv(4)) = 0 then
        wp := to_integer(unsigned(rnd_slv(2))) mod 3;
      end if;
      i_w1_addr  <= std_logic_vector(to_unsigned(40 * 2048 + wp * 2048 + to_integer(unsigned(rnd_slv(6))), 20));
      i_w1_wdata <= rnd_slv(32);
      i_w1_be    <= rnd_slv(4);
      i_w1_nmask <= rnd_slv(8);
      -- the second write lane: the same words, a page of its own (the two lanes can ask for the same word)
      if unsigned(rnd_slv(4)) = 0 then
        wp2 := to_integer(unsigned(rnd_slv(2))) mod 3;
      end if;
      i_w2_addr  <= std_logic_vector(to_unsigned(40 * 2048 + wp2 * 2048 + to_integer(unsigned(rnd_slv(6))), 20));
      i_w2_wdata <= rnd_slv(32);
      i_w2_be    <= rnd_slv(4);
      i_w2_nmask <= rnd_slv(8);
      i_w2_req   <= '1';
      wait for 1 ps;
      if o_w1_ready = '1' and rnd_slv(2) /= "00" then
        i_w1_valid <= '1';
        ref_write(to_integer(unsigned(i_w1_addr)), i_w1_wdata, i_w1_be, i_w1_nmask);
        n := n + 1;
      else
        i_w1_valid <= '0';
      end if;
      wait for 1 ps;
      if o_w2_ready = '1' and rnd_slv(2) /= "00" then
        assert not (i_w1_valid = '1' and i_w1_addr = i_w2_addr) report "the two write lanes take the same word" severity failure;
        i_w2_valid <= '1';
        ref_write(to_integer(unsigned(i_w2_addr)), i_w2_wdata, i_w2_be, i_w2_nmask);
        n2 := n2 + 1;
      else
        i_w2_valid <= '0';
      end if;
      if i_valid = '1' and o_ready = '1' then
        if i_we = '1' then
          ref_write(to_integer(unsigned(i_addr)), i_wdata, i_be, i_nmask);
        else
          expq.push(axi_mem.rget(to_integer(unsigned(i_addr))));
        end if;
        n_acc := n_acc + 1;
      end if;
      wait until rising_edge(clk);
    end loop;
    i_w1_valid <= '0';
    i_w2_valid <= '0';
    i_w2_req   <= '0';
    i_valid    <= '0';
    drain;
    assert n2 > 100 or NB < 4 report "the second write lane took too few writes (" & integer'image(n2) & ")" severity failure;
    report "second write lane: " & integer'image(n2) & " writes" severity note;
    n2 := 0;
    assert n > 1000 or NU + NBR < 3 report "T11: the write lane took too few writes (" & integer'image(n) & ")" severity failure;
    report "T11: " & integer'image(n) & " writes on the lane" severity note;
    check_counts("T11");
    stat("T11", c0);

    -- T12: the line lane together with the client port and the write lane (the stimulus of T12)
    if LINE then
    ln_run <= '1';
    c0 := cyc;
    n := 0;
    wait until rising_edge(clk);
    for t in 1 to 40000 loop
      if i_valid = '0' or o_ready = '1' then
        a := 40 * 2048 + to_integer(unsigned(rnd_slv(2))) mod 3 * 2048 + to_integer(unsigned(rnd_slv(6)));
        if unsigned(rnd_slv(12)) < 3 then
          a := (50 + to_integer(unsigned(rnd_slv(5)))) * 2048 + to_integer(unsigned(rnd_slv(11)));
        end if;
        i_valid <= rnd_slv(3)(0) or rnd_slv(3)(1);
        i_we    <= rnd_slv(1)(0);
        i_addr  <= std_logic_vector(to_unsigned(a, 20));
        i_wdata <= rnd_slv(32);
        i_be    <= rnd_slv(4);
        i_nmask <= rnd_slv(8);
      end if;
      -- the lane needs the same page as in the clock before: a new page after some clocks
      if unsigned(rnd_slv(4)) = 0 then
        wp := to_integer(unsigned(rnd_slv(2))) mod 3;
      end if;
      i_w1_addr  <= std_logic_vector(to_unsigned(40 * 2048 + wp * 2048 + to_integer(unsigned(rnd_slv(6))), 20));
      i_w1_wdata <= rnd_slv(32);
      i_w1_be    <= rnd_slv(4);
      i_w1_nmask <= rnd_slv(8);
      -- the second write lane: the same words, a page of its own (the two lanes can ask for the same word)
      if unsigned(rnd_slv(4)) = 0 then
        wp2 := to_integer(unsigned(rnd_slv(2))) mod 3;
      end if;
      i_w2_addr  <= std_logic_vector(to_unsigned(40 * 2048 + wp2 * 2048 + to_integer(unsigned(rnd_slv(6))), 20));
      i_w2_wdata <= rnd_slv(32);
      i_w2_be    <= rnd_slv(4);
      i_w2_nmask <= rnd_slv(8);
      i_w2_req   <= '1';
      wait for 1 ps;
      if o_w1_ready = '1' and rnd_slv(2) /= "00" then
        i_w1_valid <= '1';
        ref_write(to_integer(unsigned(i_w1_addr)), i_w1_wdata, i_w1_be, i_w1_nmask);
        n := n + 1;
      else
        i_w1_valid <= '0';
      end if;
      wait for 1 ps;
      if o_w2_ready = '1' and rnd_slv(2) /= "00" then
        assert not (i_w1_valid = '1' and i_w1_addr = i_w2_addr) report "the two write lanes take the same word" severity failure;
        i_w2_valid <= '1';
        ref_write(to_integer(unsigned(i_w2_addr)), i_w2_wdata, i_w2_be, i_w2_nmask);
        n2 := n2 + 1;
      else
        i_w2_valid <= '0';
      end if;
      if i_valid = '1' and o_ready = '1' then
        if i_we = '1' then
          ref_write(to_integer(unsigned(i_addr)), i_wdata, i_be, i_nmask);
        else
          expq.push(axi_mem.rget(to_integer(unsigned(i_addr))));
        end if;
        n_acc := n_acc + 1;
      end if;
      wait until rising_edge(clk);
    end loop;
    i_w1_valid <= '0';
    i_w2_valid <= '0';
    i_w2_req   <= '0';
    i_valid    <= '0';
    drain;
    assert n2 > 100 or NB < 4 report "the second write lane took too few writes (" & integer'image(n2) & ")" severity failure;
    report "second write lane: " & integer'image(n2) & " writes" severity note;
    n2 := 0;
    assert n > 1000 report "T12: the write lane took too few writes" severity failure;
    report "T12: " & integer'image(n) & " writes on the lane" severity note;
    ln_run <= '0';
    for k in 1 to 400 loop
      wait until rising_edge(clk);
    end loop;
    assert ln_ok > 800 and ln_missed > 10 and ln_strict > 3000
      report "T12: too few line reads (" & integer'image(ln_ok) & " lines, " & integer'image(ln_missed) & " misses)" severity failure;
    report "T12: " & integer'image(ln_ok) & " lines, " & integer'image(ln_strict) & " words checked, " &
      integer'image(ln_missed) & " misses, " & integer'image(ln_fast) & " lines in the shortest time" severity note;
    check_counts("T12");
    stat("T12", c0);
    end if;

    -- final flush and compare
    flush;
    drain;
    compare_mem("final");
    report "gs_pcache_tb: " & integer'image(n_reads) & " reads checked, " & integer'image(cyc) & " clocks, AXI read " &
      integer'image(rd_bytes) & " bytes, AXI write " & integer'image(wr_bytes) & " bytes" severity note;
    report "gs_pcache_tb: PASS" severity note;
    std.env.finish;
  end process;

end architecture sim;
