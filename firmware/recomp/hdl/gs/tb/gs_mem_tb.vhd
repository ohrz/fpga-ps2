-------------------------------------------------------------------------------
-- Title      : Testbench of gs_mem with an AXI4 memory model (PLAN M5)
-- File       : gs_mem_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Tests gs_mem with axi_mem_model (random latency, random ready and valid gaps).
-- The testbench keeps a reference array of 4 MiB. It updates the reference at
-- each write request and takes the expected read data from the reference at
-- each read request. A checker compares every read data in order.
-- After each test the testbench flushes the cache and compares the model
-- memory with the reference array word by word (byte by byte).
-- Tests: random accesses (wide and in a small range), a sprite fill in page
-- order and in row order (addresses from gs_addr), a Z-test read-modify-write
-- stream to two pages, a texture read stream from a third page, a full frame
-- mix of the three, a host transfer of a linear block with nibble masks, and
-- random accesses with flushes between them.
-- Tests for the write-validate lines and the victim buffer: T7b a host transfer
-- with full words (the AXI read bytes must be 0), T10 a write of 6 lines to one
-- set with an immediate read of the evicted lines (victim in flight), T10b the
-- same with a clean next victim (a read of the line in the buffer), T11 sparse
-- full-word writes (partly valid lines), T12 a flush at once after an accepted
-- request, T13 requests during a flush. Each wait has a time limit.
-- Tests T0 and T14 to T16 (directed): T0 a write and a read of line 0 right after the reset (tag 0 and
-- valid 0), T14 a reset with a dirty line (the line is lost, the cache is empty) and the exact counters
-- of a known request sequence, T15 an AXI error (SLVERR, EXOKAY, DECERR) in a read beat and in a write
-- response (o_axi_err is sticky, a reset clears it, a clear pulse on i_err_clr clears it, a new error
-- sets it again, an error in the clock of the clear pulse wins), T16 the second flush writes nothing.
-- Checks in all tests: cnt_access = number of requests, cnt_miss <= cnt_access, cnt_fill <= cnt_miss,
-- AXI read bytes = 256 x cnt_fill, AXI write bytes = 256 x cnt_wb, o_idle is 0 while an AXI burst is
-- open and during a flush, no request is taken from the flush request to o_flush_done, and the
-- second flush after a test writes no byte. The unit has C_BASE /= 0. The testbench subtracts it
-- before the model. A failure of a compare ends the simulation with severity failure.
-- The report has the hit rate, the clocks for each access and the AXI bytes.
-- Generic SCALE changes the length of the tests in percent. Generic W_DELAY
-- delays the write data in the model, thus a read of a line that is still in
-- the victim buffer reads stale DDR data if the unit does not wait.
-- Generic W_BEFORE_AW (default false) goes to the model: the model gives AWREADY
-- only after WVALID. A unit that waits for AWREADY before WVALID stops then,
-- and a time limit of the testbench finds it.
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

entity gs_mem_tb is
  generic (
    SEED     : positive := 1;
    MAX_LAT  : natural  := 12;
    GAP_PCT  : natural  := 30;
    SET_BITS : natural  := 6;
    SCALE    : natural  := 100;
    W_DELAY  : natural  := 32;    -- clocks from AW to the first W beat in the model
    W_BEFORE_AW : boolean := false  -- model: AWREADY only after WVALID of the burst
  );
end entity gs_mem_tb;

architecture sim of gs_mem_tb is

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

  -- the unit has a base address that is not 0. The testbench subtracts it before the model.
  constant C_BASE_TB : std_logic_vector(31 downto 0) := x"40000F00";
  signal araddr_m, awaddr_m : std_logic_vector(31 downto 0);

  -- error injection: the response with the number idx (counted from cnt_clr) is not OKAY
  signal inj_r_en, inj_b_en : std_logic := '0';
  signal inj_r_idx, inj_b_idx : natural := 0;
  signal inj_val : std_logic_vector(1 downto 0) := "10";
  signal r_cnt, b_cnt : natural := 0;
  signal cnt_clr : std_logic := '0';

  -- clear pulse of o_axi_err: from the test (err_clr_t), and in the clock of an error response (err_co)
  signal i_err_clr, err_clr_t, err_co : std_logic := '0';

  -- gs_addr for the address streams
  signal a_valid : std_logic := '0';
  signal a_psm   : std_logic_vector(5 downto 0) := (others => '0');
  signal a_bp    : std_logic_vector(13 downto 0) := (others => '0');
  signal a_bw    : std_logic_vector(5 downto 0) := (others => '0');
  signal a_x, a_y : std_logic_vector(10 downto 0) := (others => '0');
  signal a_ovalid : std_logic;
  signal a_oaddr  : std_logic_vector(21 downto 0);
  signal a_onib   : std_logic;
  signal a_osize  : std_logic_vector(1 downto 0);

  signal cyc : natural := 0;

  shared variable rg  : rng_t;

  type fifo_t is protected
    procedure push (v : std_logic_vector(31 downto 0));
    impure function pop return std_logic_vector;
    impure function count return natural;
  end protected fifo_t;

  type fifo_t is protected body
    type arr_t is array (0 to 255) of std_logic_vector(31 downto 0);
    variable a : arr_t;
    variable h, t, n : natural := 0;
    procedure push (v : std_logic_vector(31 downto 0)) is
    begin
      assert n < 256 report "fifo overflow" severity failure;
      a(t) := v; t := (t + 1) mod 256; n := n + 1;
    end procedure;
    impure function pop return std_logic_vector is
      variable r : std_logic_vector(31 downto 0);
    begin
      assert n > 0 report "unexpected read data (fifo empty)" severity failure;
      r := a(h); h := (h + 1) mod 256; n := n - 1;
      return r;
    end function;
    impure function count return natural is
    begin
      return n;
    end function;
  end protected body fifo_t;

  shared variable expq : fifo_t;
  signal n_reads   : natural := 0;
  signal n_errors  : natural := 0;
  signal n_fdone   : natural := 0;

begin

  clk <= not clk after 5 ns;
  cyc <= cyc + 1 when rising_edge(clk);

  araddr_m <= std_logic_vector(unsigned(araddr) - unsigned(C_BASE_TB));
  awaddr_m <= std_logic_vector(unsigned(awaddr) - unsigned(C_BASE_TB));
  rresp <= inj_val when (inj_r_en = '1' and rvalid = '1' and r_cnt = inj_r_idx) else rresp_m;
  bresp <= inj_val when (inj_b_en = '1' and bvalid = '1' and b_cnt = inj_b_idx) else bresp_m;
  i_err_clr <= err_clr_t or (err_co and ((rvalid and rready and (rresp(1) or rresp(0))) or
                                         (bvalid and bready and (bresp(1) or bresp(0)))));

  dut : entity work.gs_mem
    generic map (SET_BITS => SET_BITS, C_BASE => C_BASE_TB)
    port map (
      clk => clk, rst => rst,
      i_valid => i_valid, o_ready => o_ready, i_we => i_we, i_addr => i_addr,
      i_wdata => i_wdata, i_be => i_be, i_nmask => i_nmask,
      o_rvalid => o_rvalid, o_rdata => o_rdata,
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

  addr_u : entity work.gs_addr
    port map (clk => clk, i_valid => a_valid, i_psm => a_psm, i_bp => a_bp, i_bw => a_bw,
              i_x => a_x, i_y => a_y, o_valid => a_ovalid, o_addr => a_oaddr,
              o_nibble => a_onib, o_size => a_osize);

  -- checker: every read data in order against the reference at the request
  p_check : process (clk)
    variable e : std_logic_vector(31 downto 0);
  begin
    if rising_edge(clk) then
      if o_fdone = '1' then
        n_fdone <= n_fdone + 1;
      end if;
      if o_rvalid = '1' then
        e := expq.pop;
        n_reads <= n_reads + 1;
        if o_rdata /= e then
          report "READ DATA ERROR: got " & to_hstring(o_rdata) & " expected " & to_hstring(e)
            severity failure;
        end if;
      end if;
    end if;
  end process;

  -- counts of the responses for the error injection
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

  -- monitor: counters, o_idle, the flush window and the skid buffer
  p_mon : process (clk)
    alias dut_sk_valid is <<signal .gs_mem_tb.dut.sk_valid : std_logic>>;
    alias dut_s1_valid is <<signal .gs_mem_tb.dut.s1_valid : std_logic>>;
    variable wb_out    : integer := 0;      -- write bursts with an accepted address and no response
    variable rd_out    : integer := 0;      -- read bursts with an accepted address and no last beat
    variable fl_open   : boolean := false;  -- from the clock after the flush request to the flush done
    variable fl_edge   : boolean := false;  -- the flush request was sampled at this edge
    variable skid_bad  : natural := 0;
  begin
    if rising_edge(clk) then
      if rst = '0' then
        -- a request is never in the skid buffer when stage 1 is empty
        if dut_sk_valid = '1' and dut_s1_valid = '0' then skid_bad := skid_bad + 1; end if;
        assert skid_bad = 0 report "skid buffer full while stage 1 is empty" severity failure;
        assert unsigned(cnt_miss) <= unsigned(cnt_access) report "cnt_miss is larger than cnt_access" severity failure;
        assert unsigned(cnt_fill) <= unsigned(cnt_miss) report "cnt_fill is larger than cnt_miss" severity failure;
        -- open AXI bursts: the unit is not idle
        if wb_out > 0 or awvalid = '1' or wvalid = '1' or rd_out > 0 or arvalid = '1' then
          assert o_idle = '0' report "o_idle is 1 while an AXI burst is open" severity failure;
        end if;
        -- the flush window: no request is taken and the unit is not idle
        if fl_open then
          assert not (i_valid = '1' and o_ready = '1') report "a request is taken during a flush" severity failure;
          if o_fdone = '0' then
            assert o_idle = '0' report "o_idle is 1 during a flush" severity failure;
          end if;
        end if;
      end if;
      if awvalid = '1' and awready = '1' then wb_out := wb_out + 1; end if;
      if bvalid = '1' and bready = '1' then wb_out := wb_out - 1; end if;
      if arvalid = '1' and arready = '1' then rd_out := rd_out + 1; end if;
      if rvalid = '1' and rready = '1' and rlast = '1' then rd_out := rd_out - 1; end if;
      if fl_open and o_fdone = '1' then fl_open := false; end if;
      if i_flush = '1' then fl_open := true; end if;
      if rst = '1' then
        wb_out := 0; rd_out := 0; fl_open := false;
      end if;
    end if;
  end process;

  p_main : process
    -- reference model of a write (written independently of the DUT)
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
    end procedure;

    -- one request, one clock when the unit is ready
    variable tmo : natural;
    variable n_fp : natural := 0;                    -- flush pulses issued
    variable n_acc : natural := 0;                   -- requests taken since the reset
    variable rb_base, wb_base : natural := 0;        -- AXI bytes of the model at the last reset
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
        assert tmo < 200000 report "timeout: o_ready stays low" severity failure;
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
        assert tmo < 200000 report "timeout: unit does not become idle" severity failure;
      end loop;
      idle(3);
    end procedure;

    procedure flush is
    begin
      i_flush <= '1';
      n_fp := n_fp + 1;
      wait until rising_edge(clk);
      i_flush <= '0';
      tmo := 0;
      loop
        wait until rising_edge(clk);
        exit when o_fdone = '1';
        tmo := tmo + 1;
        assert tmo < 200000 report "timeout: no flush done" severity failure;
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
        report name & ": first mismatch at word " & integer'image(f) & " model " &
          to_hstring(axi_mem.get(f)) & " reference " & to_hstring(axi_mem.rget(f)) severity error;
      end if;
      assert bad = 0 report name & ": " & integer'image(bad) & " words differ" severity failure;
    end procedure;

    -- address stream from gs_addr (one pixel in each clock)
    type addr_arr_t is array (0 to 65535) of natural;
    variable ca : addr_arr_t;     -- frame addresses
    variable za : addr_arr_t;     -- Z addresses
    variable ta : addr_arr_t;     -- texture addresses
    variable npx : natural;

    procedure gen_addr (psm : std_logic_vector(5 downto 0); bp : natural; bw : natural;
                        w : natural; h : natural; variable arr : out addr_arr_t) is
      variable k : natural := 0;
      variable m : natural := 0;
    begin
      a_psm <= psm; a_bp <= std_logic_vector(to_unsigned(bp mod 16384, 14));   -- the page number has 14 bits
      a_bw <= std_logic_vector(to_unsigned(bw, 6));
      for y in 0 to h - 1 loop
        for x in 0 to w - 1 loop
          a_valid <= '1';
          a_x <= std_logic_vector(to_unsigned(x, 11));
          a_y <= std_logic_vector(to_unsigned(y, 11));
          wait until rising_edge(clk);
          if a_ovalid = '1' then
            arr(m) := to_integer(unsigned(a_oaddr(21 downto 2)));
            m := m + 1;
          end if;
        end loop;
      end loop;
      a_valid <= '0';
      wait until rising_edge(clk);
      wait until rising_edge(clk);
      while m < w * h loop
        arr(m) := to_integer(unsigned(a_oaddr(21 downto 2)));
        m := m + 1;
      end loop;
    end procedure;

    -- statistics of a test
    variable t_cyc0, t_acc0, t_miss0, t_rb0, t_wb0, t_fl0, t_sb0 : natural;
    variable t_n : natural;
    variable t_w3 : natural;
    procedure t_begin is
    begin
      drain;
      t_cyc0 := cyc;
      t_acc0 := to_integer(unsigned(cnt_access));
      t_miss0 := to_integer(unsigned(cnt_miss));
      t_rb0 := rd_bytes;
      t_wb0 := wr_bytes;
      t_fl0 := to_integer(unsigned(cnt_fill));
      t_sb0 := wr_sbytes;
    end procedure;

    procedure t_end (name : string) is
      variable cl, ac, ms, rb, wb, rb2, wb2, sb2 : natural;
      variable hr, cpa : real;
      variable l : line;
    begin
      drain;
      cl := 0;
      if cyc - t_cyc0 > 6 then cl := cyc - t_cyc0 - 6; end if;   -- minus the idle clocks of drain
      ac := to_integer(unsigned(cnt_access)) - t_acc0;
      ms := to_integer(unsigned(cnt_miss)) - t_miss0;
      rb := rd_bytes - t_rb0;
      wb := wr_bytes - t_wb0;
      flush;
      rb2 := rd_bytes - t_rb0;
      wb2 := wr_bytes - t_wb0;
      sb2 := wr_sbytes - t_sb0;
      compare_mem(name);
      -- counters against the requests and against the AXI bytes
      assert to_integer(unsigned(cnt_access)) = n_acc
        report name & ": cnt_access " & integer'image(to_integer(unsigned(cnt_access))) & " requests " & integer'image(n_acc)
        severity failure;
      assert unsigned(cnt_miss) <= unsigned(cnt_access) report name & ": cnt_miss > cnt_access" severity failure;
      assert unsigned(cnt_fill) <= unsigned(cnt_miss) report name & ": cnt_fill > cnt_miss" severity failure;
      assert rd_bytes - rb_base = 256 * to_integer(unsigned(cnt_fill))
        report name & ": AXI read bytes " & integer'image(rd_bytes - rb_base) & " cnt_fill " &
               integer'image(to_integer(unsigned(cnt_fill))) severity failure;
      assert wr_bytes - wb_base = 256 * to_integer(unsigned(cnt_wb))
        report name & ": AXI write bytes " & integer'image(wr_bytes - wb_base) & " cnt_wb " &
               integer'image(to_integer(unsigned(cnt_wb))) severity failure;
      -- a second flush has no dirty line: no write
      t_w3 := wr_bytes;
      flush;
      assert wr_bytes = t_w3 report name & ": the second flush wrote " & integer'image(wr_bytes - t_w3) & " bytes" severity failure;
      assert wr_bytes - wb_base = 256 * to_integer(unsigned(cnt_wb))
        report name & ": cnt_wb after the second flush" severity failure;
      if ac > 0 then
        hr := 100.0 * real(ac - ms) / real(ac);
        cpa := real(cl) / real(ac);
      else
        hr := 0.0; cpa := 0.0;
      end if;
      write(l, string'("RESULT PASS ") & name & ": accesses " & integer'image(ac) &
        ", misses " & integer'image(ms) &
        ", hit rate " & integer'image(integer(hr * 10.0) / 10) & "." & integer'image(integer(hr * 10.0) mod 10) & " %" &
        ", clocks " & integer'image(cl) &
        ", clocks per access " & integer'image(integer(cpa * 100.0) / 100) & "." &
        integer'image((integer(cpa * 100.0) mod 100) / 10) & integer'image(integer(cpa * 100.0) mod 10) &
        ", AXI read bytes " & integer'image(rb) & ", write bytes " & integer'image(wb) &
        ", with flush: write bytes " & integer'image(wb2) & " (strobe bytes " & integer'image(sb2) &
        "), fills " & integer'image(to_integer(unsigned(cnt_fill)) - t_fl0) & ", memory compare PASS");
      writeline(output, l);
      assert o_err = '0' report "AXI error flag set" severity failure;
    end procedure;

    variable a, k, z, n : natural;
    variable d : std_logic_vector(31 downto 0);
    variable be : std_logic_vector(3 downto 0);
    variable nm : std_logic_vector(7 downto 0);
    variable we : std_logic;
    variable hot : natural;
    type off_t is array (0 to 5) of natural;
    variable wo : off_t;
    variable lw, bl, vm, aa2 : natural;

    procedure rand_acc (lo : natural; span : natural; cnt : natural; wr_pct : natural; gp : natural) is
      variable aa : natural;
    begin
      for i in 1 to cnt loop
        aa := lo + rg.nxt(span);
        if rg.nxt(100) < wr_pct then
          if rg.nxt(4) = 0 then be := (others => '1'); else be := std_logic_vector(to_unsigned(rg.nxt(16), 4)); end if;
          if rg.nxt(3) = 0 then nm := std_logic_vector(to_unsigned(rg.nxt(256), 8)); else nm := x"FF"; end if;
          acc('1', aa, rg.word, be, nm);
        else
          rd(aa);
        end if;
        if rg.nxt(100) < gp then idle(1 + rg.nxt(3)); end if;
      end loop;
    end procedure;

  begin
    rg.init(SEED, SEED + 1000);
    axi_mem.fill_pattern(SEED);
    rst <= '1';
    idle(5);
    rst <= '0';
    idle(3);
    report "gs_mem_tb: start, SET_BITS " & integer'image(SET_BITS) & " MAX_LAT " & integer'image(MAX_LAT) &
      " GAP_PCT " & integer'image(GAP_PCT) & " SCALE " & integer'image(SCALE);

    -- T0 line 0 right after the reset: the tag is 0 and the line is not valid
    t_begin;
    wr(0, rg.word);
    rd(0);
    wr(5, rg.word);
    rd(5);
    rd(63);
    t_end("T0 line 0 after the reset");

    -- T1 random accesses over the whole 4 MiB
    t_begin;
    rand_acc(0, MEM_WORDS, 6000 * SCALE / 100, 50, 10);
    t_end("T1 random wide (4 MiB)");

    -- T2 random accesses in a range of 24 KiB (fits in the cache) and in 160 KiB
    t_begin;
    rand_acc(5 * 2048 + 100, 6144, 60000 * SCALE / 100, 50, 5);
    t_end("T2 random small range (24 KiB)");
    t_begin;
    rand_acc(300 * 2048, 40960, 30000 * SCALE / 100, 50, 5);
    t_end("T2b random range 160 KiB");

    -- T3 sprite fill PSMCT32 in page order (linear words of 8 pages) and in row order
    t_begin;
    for i in 0 to 8 * 2048 * SCALE / 100 - 1 loop
      wr(10 * 2048 + i, rg.word);
    end loop;
    t_end("T3a sprite fill, page order (8 pages)");

    gen_addr("000000", 0, 10, 640, 64 * SCALE / 100, ca);
    npx := 640 * (64 * SCALE / 100);
    t_begin;
    for i in 0 to npx - 1 loop
      wr(ca(i), rg.word);
    end loop;
    t_end("T3b sprite fill PSMCT32 640x64, row order");

    -- T4 Z test read-modify-write to two pages: frame page and Z page, 64x32 pixels
    gen_addr("000000", 32 * 100, 1, 64, 32, ca);
    gen_addr("110000", 32 * 120, 1, 64, 32, za);
    t_begin;
    for rep in 1 to 4 * SCALE / 100 loop
      for i in 0 to 64 * 32 - 1 loop
        rd(za(i));
        if rg.nxt(3) /= 0 then
          wr(za(i), rg.word);
          wr(ca(i), rg.word);
        end if;
      end loop;
    end loop;
    t_end("T4 Z-test RMW, frame page + Z page");

    -- T5 texture read stream from a third page, bilinear taps (4 reads for each pixel)
    gen_addr("000000", 32 * 140, 1, 64, 32, ta);
    t_begin;
    for i in 0 to 64 * 32 * 3 * SCALE / 100 - 1 loop
      k := i mod 2048;
      rd(ta(k));
      rd(ta((k + 1) mod 2048));
      rd(ta((k + 64) mod 2048));
      rd(ta((k + 65) mod 2048));
    end loop;
    t_end("T5 texture read stream, 4 taps");

    -- T6 frame mix: row-major triangle fill of 640x32 with Z test and texture (3 pages stream)
    gen_addr("000000", 32 * 200, 10, 640, 32, ca);
    gen_addr("110000", 32 * 600, 10, 640, 32, za);
    t_begin;
    for i in 0 to 640 * 32 * SCALE / 100 - 1 loop
      rd(za(i));
      rd(ta(i mod 2048));
      if rg.nxt(4) /= 0 then
        wr(za(i), rg.word);
        wr(ca(i), rg.word);
      end if;
    end loop;
    t_end("T6 frame 640x32: Z read, texture read, Z+color write");

    -- T7 host transfer: linear block of 512 KiB, 4-bit style nibble masks in part of the words
    t_begin;
    for i in 0 to 131072 * SCALE / 100 - 1 loop
      if i mod 5 = 3 then
        acc('1', 700 * 1024 + i, rg.word, "1111", std_logic_vector(to_unsigned(rg.nxt(255) + 1, 8)));
      elsif i mod 7 = 2 then
        acc('1', 700 * 1024 + i, rg.word, std_logic_vector(to_unsigned(rg.nxt(15) + 1, 4)), x"FF");
      else
        wr(700 * 1024 + i, rg.word);
      end if;
    end loop;
    t_end("T7 host transfer, 512 KiB linear, nibble masks");

    -- T9 hazards: back-to-back accesses to the same word and to neighbour words, no gaps
    t_begin;
    rand_acc(900 * 1024 + 3, 3, 20000 * SCALE / 100, 60, 0);
    rand_acc(901 * 1024 + 60, 8, 20000 * SCALE / 100, 50, 0);   -- crosses a line border
    t_end("T9 same-word read/write hazards, no gaps");

    -- T8 random accesses with flushes in between (flush, then read back and write again)
    t_begin;
    for r in 1 to 8 loop
      rand_acc(2048 * (r * 3), 12288, 4000 * SCALE / 100, 60, 10);
      drain;
      flush;
      compare_mem("T8 mid flush " & integer'image(r));
      rand_acc(2048 * (r * 3), 12288, 1000 * SCALE / 100, 30, 10);
    end loop;
    t_end("T8 random with 8 mid flushes");

    -- T7b host transfer with full words only: no line needs a fetch
    t_begin;
    for i in 0 to 131072 * SCALE / 100 - 1 loop
      wr(840 * 1024 + i, rg.word);
    end loop;
    t_end("T7b host transfer, 512 KiB linear, full words");

    -- T10 victim in flight: 6 lines in one set (4 ways), then reads of the evicted lines at once
    t_begin;
    for r in 0 to 150 * SCALE / 100 loop
      bl := 4096 + rg.nxt(64);
      vm := r mod 4;
      for kk in 0 to 5 loop
        wo(kk) := rg.nxt(64);
      end loop;
      for kk in 0 to 5 loop
        lw := (bl + 256 * kk) * 64;
        if vm = 0 then
          for w in 0 to 63 loop
            wr(lw + w, rg.word);
          end loop;
        elsif vm = 2 then
          for w in 0 to 3 loop
            wr(lw + (wo(kk) + w) mod 64, rg.word);
          end loop;
        else
          wr(lw + wo(kk), rg.word);
        end if;
        if vm = 1 and kk >= 4 then
          -- read the lines that may be the victim at once after the write
          for jj in 0 to kk - 1 loop
            rd((bl + 256 * jj) * 64 + wo(jj));
          end loop;
        end if;
      end loop;
      for kk in 5 downto 0 loop
        lw := (bl + 256 * kk) * 64;
        rd(lw + wo(kk));
        rd(lw + rg.nxt(64));
        if vm = 3 then
          rd(lw + (wo(kk) + 63) mod 64);
        end if;
      end loop;
    end loop;
    t_end("T10 victim in flight: 6 lines in a set, read of evicted lines");

    -- T10b victim in flight, the next victim is clean: write A, read B C D, write E (evicts A),
    -- then read A at once. The unit must not read A from the DDR before the write-back of A ends.
    t_begin;
    for r in 0 to 150 * SCALE / 100 loop
      bl := 8192 + (r mod 64) + 64 * (r / 64);
      for kk in 0 to 5 loop
        wo(kk) := rg.nxt(64);
      end loop;
      wr(bl * 64 + wo(0), rg.word);
      for kk in 1 to 3 loop
        rd((bl + 256 * kk) * 64 + wo(kk));
      end loop;
      wr((bl + 1024) * 64 + wo(4), rg.word);
      rd(bl * 64 + wo(0));
      rd(bl * 64 + rg.nxt(64));
      rd((bl + 1024) * 64 + wo(4));
    end loop;
    t_end("T10b victim in flight, clean next victim, read of the evicted line");

    -- T11 sparse full-word writes in 400 lines (more than the cache), partial writes and reads
    t_begin;
    for i in 0 to 40000 * SCALE / 100 - 1 loop
      aa2 := (2000 + rg.nxt(400)) * 64 + rg.nxt(6) * 9 + rg.nxt(3);
      z := rg.nxt(10);
      if z < 6 then
        wr(aa2, rg.word);
      elsif z = 6 then
        acc('1', aa2, rg.word, std_logic_vector(to_unsigned(rg.nxt(15) + 1, 4)),
            std_logic_vector(to_unsigned(rg.nxt(255) + 1, 8)));
      else
        rd(aa2);
      end if;
      if rg.nxt(100) < 5 then idle(1 + rg.nxt(2)); end if;
    end loop;
    t_end("T11 sparse full-word writes, partial writes, reads");

    -- T12 flush at once after an accepted request (requests in flight at the flush)
    t_begin;
    for r in 1 to 12 loop
      rand_acc(3000 * 64 + r * 4096, 20000, 20 + 5 * (r mod 4), 70, 0);
      flush;
      compare_mem("T12 flush " & integer'image(r));
    end loop;
    t_end("T12 flush after an accepted request");

    -- T13 requests offered during a flush wait until the flush is done
    t_begin;
    for r in 1 to 10 loop
      rand_acc(5000 * 64, 8000, 60, 80, 0);
      drain;
      i_flush <= '1';
      n_fp := n_fp + 1;
      wait until rising_edge(clk);
      i_flush <= '0';
      rand_acc(5000 * 64 + r * 64, 8000, 100, 50, 0);
      drain;
    end loop;
    t_end("T13 requests during a flush");
    assert n_fdone = n_fp report "flush done pulses " & integer'image(n_fdone) &
      " flush requests " & integer'image(n_fp) severity failure;


    ---------------------------------------------------------------------------
    -- T14 reset with a dirty line, then the exact counters of a known sequence
    ---------------------------------------------------------------------------
    drain;
    flush;
    wr(40 * 64 + 3, x"11112222");                       -- dirty line in the cache (no flush)
    drain;
    rb_base := rd_bytes; wb_base := wr_bytes;
    rst <= '1';
    wait until rising_edge(clk);
    wait until rising_edge(clk);
    rst <= '0';
    n_acc := 0;
    wait until rising_edge(clk);
    assert unsigned(cnt_access) = 0 and unsigned(cnt_miss) = 0 and unsigned(cnt_wb) = 0 and unsigned(cnt_fill) = 0
      report "T14: the counters are not 0 after the reset" severity failure;
    assert o_err = '0' report "T14: o_axi_err after the reset" severity failure;
    idle(6);
    assert o_idle = '1' report "T14: o_idle after the reset" severity failure;
    -- the write is lost with the reset: the reference follows the memory
    axi_mem.rset(40 * 64 + 3, axi_mem.get(40 * 64 + 3));
    t_rb0 := rd_bytes; t_wb0 := wr_bytes;
    rd(40 * 64 + 3);                                    -- cold: miss with a fill, old data
    rd(40 * 64 + 4);                                    -- same line: hit
    wr(41 * 64 + 5, x"AAAA5555");                       -- full word, new line: miss without a read
    acc('1', 42 * 64 + 7, x"12345678", "0011", x"FF");  -- partial word, new line: miss with a fill
    wr(40 * 64 + 5, x"BBBB6666");                       -- hit, the word is valid after the fill
    rd(41 * 64 + 9);                                    -- the word is not valid: miss with a merge fill
    rd(41 * 64 + 5);                                    -- hit
    drain;
    assert to_integer(unsigned(cnt_access)) = 7 report "T14: cnt_access " &
      integer'image(to_integer(unsigned(cnt_access))) & " expected 7" severity failure;
    assert to_integer(unsigned(cnt_miss)) = 4 report "T14: cnt_miss " &
      integer'image(to_integer(unsigned(cnt_miss))) & " expected 4" severity failure;
    assert to_integer(unsigned(cnt_fill)) = 3 report "T14: cnt_fill " &
      integer'image(to_integer(unsigned(cnt_fill))) & " expected 3" severity failure;
    assert to_integer(unsigned(cnt_wb)) = 0 report "T14: cnt_wb before the flush" severity failure;
    assert rd_bytes - t_rb0 = 3 * 256 report "T14: AXI read bytes " & integer'image(rd_bytes - t_rb0) severity failure;
    flush;
    assert to_integer(unsigned(cnt_wb)) = 3 report "T14: cnt_wb after the flush " &
      integer'image(to_integer(unsigned(cnt_wb))) & " expected 3" severity failure;
    assert wr_bytes - t_wb0 = 3 * 256 report "T14: AXI write bytes " & integer'image(wr_bytes - t_wb0) severity failure;
    assert to_integer(unsigned(cnt_access)) = 7 and to_integer(unsigned(cnt_miss)) = 4 and
           to_integer(unsigned(cnt_fill)) = 3 report "T14: counters changed by the flush" severity failure;
    compare_mem("T14");

    ---------------------------------------------------------------------------
    -- T15 AXI errors: o_axi_err is set by a read beat or a write response that is not OKAY,
    -- it is sticky, and a reset clears it. Each response code is tested.
    ---------------------------------------------------------------------------
    for kind in 0 to 1 loop
      for vi in 0 to 2 loop
        case vi is
          when 0 => inj_val <= "10";
          when 1 => inj_val <= "01";
          when others => inj_val <= "11";
        end case;
        drain;
        flush;
        rb_base := rd_bytes; wb_base := wr_bytes;
        rst <= '1';
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        rst <= '0';
        n_acc := 0;
        idle(6);
        assert o_err = '0' report "T15: o_axi_err after the reset" severity failure;
        cnt_clr <= '1'; wait until rising_edge(clk); cnt_clr <= '0';
        if kind = 0 then
          -- read error in beat 5 of the fill burst
          inj_r_idx <= 5; inj_r_en <= '1';
          rd(70 * 64 + 17);
          drain;
          inj_r_en <= '0';
          assert o_err = '1' report "T15: no o_axi_err after a read response " & to_string(inj_val) severity failure;
        else
          -- write error: the first write-back of the flush
          inj_b_idx <= 0; inj_b_en <= '1';
          wr(70 * 64 + 17, rg.word);
          drain;
          assert o_err = '0' report "T15: o_axi_err before the write-back" severity failure;
          flush;
          inj_b_en <= '0';
          assert o_err = '1' report "T15: no o_axi_err after a write response " & to_string(inj_val) severity failure;
        end if;
        -- the flag is sticky
        rd(70 * 64 + 17);
        rd(71 * 64 + 2);
        drain;
        assert o_err = '1' report "T15: o_axi_err is not sticky" severity failure;
        -- a clear pulse clears the flag, the unit goes on
        err_clr_t <= '1'; wait until rising_edge(clk); err_clr_t <= '0';
        idle(2);
        assert o_err = '0' report "T15: a clear pulse does not clear o_axi_err " & to_string(inj_val) severity failure;
        idle(6);
        assert o_err = '0' report "T15: o_axi_err comes back after the clear pulse" severity failure;
        -- a new error after the clear sets the flag again (a new line, so that the fill happens again)
        cnt_clr <= '1'; wait until rising_edge(clk); cnt_clr <= '0';
        if kind = 0 then
          inj_r_idx <= 5; inj_r_en <= '1';
          rd(73 * 64 + 5);
          drain;
          inj_r_en <= '0';
        else
          inj_b_idx <= 0; inj_b_en <= '1';
          wr(74 * 64 + 3, rg.word);
          drain;
          flush;
          inj_b_en <= '0';
        end if;
        assert o_err = '1' report "T15: a new error after the clear does not set o_axi_err " & to_string(inj_val)
          severity failure;
        -- an error response in the clock of the clear pulse: the flag stays 1 (o_axi_err before = 1)
        cnt_clr <= '1'; wait until rising_edge(clk); cnt_clr <= '0';
        err_co <= '1';
        if kind = 0 then
          inj_r_idx <= 5; inj_r_en <= '1';
          rd(75 * 64 + 1);
          drain;
          inj_r_en <= '0';
        else
          inj_b_idx <= 0; inj_b_en <= '1';
          wr(76 * 64 + 3, rg.word);
          drain;
          flush;
          inj_b_en <= '0';
        end if;
        err_co <= '0';
        assert o_err = '1' report "T15: the clear pulse hides an error in the same clock (before = 1) " &
          to_string(inj_val) severity failure;
        -- the same with o_axi_err = 0 before
        err_clr_t <= '1'; wait until rising_edge(clk); err_clr_t <= '0';
        idle(2);
        assert o_err = '0' report "T15: a clear pulse does not clear o_axi_err (second) " & to_string(inj_val)
          severity failure;
        cnt_clr <= '1'; wait until rising_edge(clk); cnt_clr <= '0';
        err_co <= '1';
        if kind = 0 then
          inj_r_idx <= 5; inj_r_en <= '1';
          rd(77 * 64 + 1);
          drain;
          inj_r_en <= '0';
        else
          inj_b_idx <= 0; inj_b_en <= '1';
          wr(78 * 64 + 3, rg.word);
          drain;
          flush;
          inj_b_en <= '0';
        end if;
        err_co <= '0';
        assert o_err = '1' report "T15: the clear pulse hides an error in the same clock (before = 0) " &
          to_string(inj_val) severity failure;
      end loop;
    end loop;
    inj_r_en <= '0'; inj_b_en <= '0';
    drain;
    flush;
    rb_base := rd_bytes; wb_base := wr_bytes;
    rst <= '1';
    wait until rising_edge(clk);
    wait until rising_edge(clk);
    rst <= '0';
    n_acc := 0;
    idle(6);
    assert o_err = '0' report "T15: reset does not clear o_axi_err" severity failure;
    compare_mem("T15");
    -- the unit works after the errors
    t_begin;
    rand_acc(0, 8192, 2000 * SCALE / 100, 50, 5);
    t_end("T15b random after the reset");
    assert n_fdone = n_fp report "flush done pulses " & integer'image(n_fdone) &
      " flush requests " & integer'image(n_fp) severity failure;

    assert n_errors = 0 severity failure;
    report "gs_mem_tb: ALL TESTS PASS, reads checked " & integer'image(n_reads);
    std.env.finish;
  end process;

end architecture sim;
