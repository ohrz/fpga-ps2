-------------------------------------------------------------------------------
-- Title      : Testbench of vu_p1ddr (PATH1 overflow FIFO in DDR)
-- File       : vu_p1ddr_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-14
-------------------------------------------------------------------------------
-- Description:
-- The testbench gives N quadwords (data and path bit from a hash of the index) with random gaps, takes the output
-- with random stops (some of them long) and compares the order. i_hi changes in random phases.
-- AXI slave model: a memory of the ring (LOG2_BLK blocks, small: wrap and full ring happen), random AWREADY,
-- WREADY (W waits for its address), ARREADY, random delays of B and R, R beats with random gaps, in order.
-- Checks: each output quadword, no error output, the spill mode came, the unit is in the direct mode after the
-- last quadword, and the bursts are inside the ring. NEG = true: the testbench changes one output word of the
-- model and must fail.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use std.env.all;

entity vu_p1ddr_tb is
  generic (
    N        : natural := 200000;
    LOG2_BLK : positive := 3;
    SEED     : positive := 1;
    RDY_PCT  : natural := 60;        -- AXI ready values: 1 in this part of the clocks
    NEG      : boolean := false
  );
end entity vu_p1ddr_tb;

architecture sim of vu_p1ddr_tb is
  constant BASE : std_logic_vector(31 downto 0) := x"71000000";
  constant NBEAT : positive := 16 * 2 ** LOG2_BLK;
  signal clk : std_logic := '0';
  signal rst : std_logic := '1';
  signal hi, iv, ir, ov, ordy, spill, err : std_logic := '0';
  signal id, od : std_logic_vector(128 downto 0);
  signal awaddr, araddr : std_logic_vector(31 downto 0);
  signal awlen, arlen : std_logic_vector(7 downto 0);
  signal awvalid, awready, wlast, wvalid, wready, bvalid, arvalid, arready, rlast, rvalid : std_logic := '0';
  signal wdata, rdata : std_logic_vector(127 downto 0) := (others => '0');
  signal bresp, rresp : std_logic_vector(1 downto 0) := "00";
  signal done : boolean := false;

  function item (i : natural) return std_logic_vector is
    variable v : std_logic_vector(128 downto 0);
    variable h : unsigned(31 downto 0);
  begin
    h := to_unsigned(i, 32);
    for k in 0 to 3 loop
      h := resize((h xor shift_right(h, 16)) * to_unsigned(16#045D9F3B#, 32), 32) + k;
      v(32 * k + 31 downto 32 * k) := std_logic_vector(h xor to_unsigned(i, 32));
    end loop;
    v(128) := h(7);
    return v;
  end function;
begin
  clk <= not clk after 2.5 ns when not done;

  dut : entity work.vu_p1ddr
    generic map (BASE => BASE, LOG2_BLK => LOG2_BLK, RQ_LOG2 => 6)
    port map (clk => clk, rst => rst, i_hi => hi, i_valid => iv, o_ready => ir, i_data => id,
              o_valid => ov, i_ready => ordy, o_data => od, o_spill => spill, o_error => err,
              o_awaddr => awaddr, o_awlen => awlen, o_awvalid => awvalid, i_awready => awready,
              o_wdata => wdata, o_wlast => wlast, o_wvalid => wvalid, i_wready => wready,
              i_bresp => bresp, i_bvalid => bvalid,
              o_araddr => araddr, o_arlen => arlen, o_arvalid => arvalid, i_arready => arready,
              i_rdata => rdata, i_rresp => rresp, i_rlast => rlast, i_rvalid => rvalid);

  -- input and the hi phases
  p_in : process
    variable s1, s2 : positive := SEED;
    variable u : real;
    variable i : natural := 0;
    variable gap_pct : natural := 20;
    variable ph : natural := 0;
  begin
    s2 := SEED + 77;
    wait until rst = '0';
    loop
      wait until rising_edge(clk);
      if iv = '1' and ir = '1' then i := i + 1; end if;
      if ph = 0 then
        uniform(s1, s2, u); ph := 50 + integer(u * 3000.0);
        -- hi = 1: fast input (the PATH1 FIFO fills), hi = 0: slow input
        uniform(s1, s2, u);
        if u < 0.5 then
          hi <= '1'; uniform(s1, s2, u); gap_pct := integer(u * 30.0);
        else
          hi <= '0'; uniform(s1, s2, u); gap_pct := 60 + integer(u * 39.0);
        end if;
      end if;
      ph := ph - 1;
      if i = N then iv <= '0'; hi <= '0'; exit; end if;
      if iv = '0' or ir = '1' then
        uniform(s1, s2, u);
        if u * 100.0 >= real(gap_pct) then iv <= '1'; id <= item(i); else iv <= '0'; end if;
      end if;
    end loop;
    wait;
  end process;

  -- output with random stops
  p_out : process
    variable s1, s2 : positive := SEED + 5;
    variable u : real;
    variable j : natural := 0;
    variable stop : natural := 0;
    variable nerr, nspill, nexit : natural := 0;
    variable sp_last : std_logic := '0';
    variable exp : std_logic_vector(128 downto 0);
    variable t : natural := 0;
  begin
    s2 := SEED + 99;
    while j < N loop
      uniform(s1, s2, u);
      if stop = 0 then
        if u < 0.0005 then uniform(s1, s2, u); stop := 200 + integer(u * 4000.0); end if;
        uniform(s1, s2, u);
        if u < 0.7 then ordy <= '1'; else ordy <= '0'; end if;
      else
        stop := stop - 1; ordy <= '0';
      end if;
      wait until rising_edge(clk);
      t := t + 1;
      if spill = '1' and sp_last = '0' then nspill := nspill + 1; end if;
      if spill = '0' and sp_last = '1' then nexit := nexit + 1; end if;
      sp_last := spill;
      if ov = '1' and ordy = '1' then
        exp := item(j);
        if NEG and j = N / 2 then exp(5) := not exp(5); end if;
        if od /= exp then
          nerr := nerr + 1;
          if nerr < 5 then report "item " & integer'image(j) & ": wrong output" severity error; end if;
        end if;
        j := j + 1;
      end if;
      if t > 400 * N + 100000 then report "timeout at item " & integer'image(j) severity failure; end if;
    end loop;
    if err = '1' then nerr := nerr + 1; report "o_error is 1" severity error; end if;
    -- after the last quadword the unit must go back to the direct mode
    for k in 1 to 2000 loop
      exit when spill = '0';
      wait until rising_edge(clk);
    end loop;
    if spill = '1' then nerr := nerr + 1; report "the unit stays in the spill mode after the end" severity error; end if;
    if nspill = 0 then nerr := nerr + 1; report "the spill mode did not come" severity error; end if;
    report "vu_p1ddr_tb: " & integer'image(N) & " quadwords, " & integer'image(nspill) & " spill phases, " &
           integer'image(t) & " clocks, " & integer'image(nerr) & " errors";
    if nerr = 0 then report "vu_p1ddr_tb PASS"; else report "vu_p1ddr_tb FAIL" severity failure; end if;
    done <= true;
    finish;
  end process;

  rst <= '1', '0' after 50 ns;

  -- AXI slave
  p_axi : process
    type mem_t is array (0 to NBEAT - 1) of std_logic_vector(127 downto 0);
    variable mem : mem_t := (others => (others => '0'));
    type q_t is array (0 to 63) of natural;
    variable awq, arq : q_t;
    variable bq : q_t;                     -- time of each B response
    variable aw_n, ar_n, b_n : natural := 0;
    variable wbeat, rbeat : natural := 0;
    variable s1, s2 : positive := SEED + 11;
    variable u : real;
    variable t : natural := 0;
    variable r_wait : natural := 0;
    variable a : natural;
  begin
    s2 := SEED + 33;
    loop
      wait until rising_edge(clk);
      t := t + 1;
      -- handshakes of the clock edge
      if awvalid = '1' and awready = '1' then
        a := to_integer(unsigned(awaddr) - unsigned(BASE)) / 16;
        assert awlen = x"0F" and a mod 16 = 0 and a < NBEAT report "bad write burst" severity failure;
        awq(aw_n) := a; aw_n := aw_n + 1;
      end if;
      if wvalid = '1' and wready = '1' then
        mem(awq(0) + wbeat) := wdata;
        assert (wlast = '1') = (wbeat = 15) report "bad WLAST" severity failure;
        wbeat := wbeat + 1;
        if wbeat = 16 then
          wbeat := 0;
          for k in 0 to 62 loop awq(k) := awq(k + 1); end loop;
          aw_n := aw_n - 1;
          uniform(s1, s2, u); bq(b_n) := t + integer(u * 60.0); b_n := b_n + 1;
        end if;
      end if;
      if arvalid = '1' and arready = '1' then
        a := to_integer(unsigned(araddr) - unsigned(BASE)) / 16;
        assert arlen = x"0F" and a mod 16 = 0 and a < NBEAT report "bad read burst" severity failure;
        arq(ar_n) := a; ar_n := ar_n + 1;
        if ar_n = 1 then uniform(s1, s2, u); r_wait := 10 + integer(u * 80.0); end if;
      end if;
      if rvalid = '1' then
        rbeat := rbeat + 1;
        if rbeat = 16 then
          rbeat := 0;
          for k in 0 to 62 loop arq(k) := arq(k + 1); end loop;
          ar_n := ar_n - 1;
          uniform(s1, s2, u); r_wait := integer(u * 40.0);
        end if;
      end if;
      -- new values
      uniform(s1, s2, u); if u * 100.0 < real(RDY_PCT) then awready <= '1'; else awready <= '0'; end if;
      uniform(s1, s2, u); if u * 100.0 < real(RDY_PCT) and aw_n > 0 then wready <= '1'; else wready <= '0'; end if;
      uniform(s1, s2, u); if u * 100.0 < real(RDY_PCT) and ar_n < 8 then arready <= '1'; else arready <= '0'; end if;
      bvalid <= '0';
      if b_n > 0 and bq(0) <= t then
        bvalid <= '1';
        for k in 0 to 62 loop bq(k) := bq(k + 1); end loop;
        b_n := b_n - 1;
      end if;
      rvalid <= '0'; rlast <= '0';
      if ar_n > 0 then
        if r_wait > 0 then
          r_wait := r_wait - 1;
        else
          uniform(s1, s2, u);
          if u < 0.8 then
            rvalid <= '1'; rdata <= mem(arq(0) + rbeat);
            if rbeat = 15 then rlast <= '1'; end if;
          end if;
        end if;
      end if;
    end loop;
  end process;
end architecture sim;
