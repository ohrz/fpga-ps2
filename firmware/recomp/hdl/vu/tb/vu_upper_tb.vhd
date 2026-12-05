-------------------------------------------------------------------------------
-- Title      : Testbench of vu_upper with programs of vu_upper_vectors.cpp
-- File       : vu_upper_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-10
-------------------------------------------------------------------------------
-- Description:
-- Loads the register file (R lines) and I, Q (Q line). Then it gives the words of the X and
-- N lines in order (GAP_PCT percent empty clocks). The checker reads the file a second time
-- and compares each write-back (target, value, MAC flags, flags bit) with the next X line.
-- Checks: the values, the number of results, the end (o_idle) before a time limit.
-- Reports the words, the results and the clocks (the issue waits of the RAW rule are in them).
-- NEG = true changes bit 0 of the first expected value (negative control).
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use std.env.all;

entity vu_upper_tb is
  generic (
    VECTORS : string := "vu_upper_host.txt";
    EXACT   : boolean := false;
    FAST    : boolean := false;
    LEAN    : boolean := false;        -- the short float unit of the vuops rules (needs EXACT = false)
    LAT4    : boolean := false;        -- LEAN with 4 clocks (K243)
    GAP_PCT : natural := 10;
    NEG     : boolean := false
  );
end entity vu_upper_tb;

architecture sim of vu_upper_tb is
  signal clk : std_logic := '0';
  signal rst : std_logic := '1';
  signal iv, rdy, unsup, wbv, wbf, idle, ldv : std_logic := '0';
  signal hi, ri, rq : std_logic_vector(31 downto 0) := (others => '0');
  signal wbr, ldr : std_logic_vector(5 downto 0) := (others => '0');
  signal wbd, ldd : std_logic_vector(127 downto 0) := (others => '0');
  signal wbm : std_logic_vector(15 downto 0);
  signal eof : boolean := false;
  signal nres : natural := 0;
  signal t_start, t_end : natural := 0;
  signal cycles : natural := 0;
begin
  clk <= not clk after 2.5 ns;
  process (clk) begin if rising_edge(clk) then cycles <= cycles + 1; end if; end process;

  dut : entity work.vu_upper
    generic map (FAST => FAST, EXACT => EXACT, LEAN => LEAN, LAT4 => LAT4)
    port map (clk => clk, rst => rst, i_valid => iv, o_ready => rdy, i_hi => hi, i_i => ri, i_q => rq,
      o_unsup => unsup, o_wb_valid => wbv, o_wb_reg => wbr, o_wb_data => wbd, o_wb_mac => wbm,
      o_wb_flags => wbf, o_idle => idle, i_ld_valid => ldv, i_ld_reg => ldr, i_ld_data => ldd);

  p_in : process
    file f : text;
    variable st : file_open_status;
    variable l : line;
    variable tag : character;
    variable k, n : integer := 0;
    variable v : std_logic_vector(127 downto 0);
    variable w, a, b : std_logic_vector(31 downto 0);
    variable s : unsigned(31 downto 0) := x"1234ABCD";
  begin
    file_open(st, f, VECTORS, read_mode);
    assert st = open_ok report "cannot open " & VECTORS severity failure;
    for j in 0 to 3 loop wait until rising_edge(clk); end loop;
    rst <= '0';
    while not endfile(f) loop
      readline(f, l);
      next when l'length = 0;
      read(l, tag);
      if tag = 'R' then
        read(l, k); hread(l, v);
        ldv <= '1'; ldr <= std_logic_vector(to_unsigned(k, 6)); ldd <= v;
        wait until rising_edge(clk);
        ldv <= '0';
      elsif tag = 'Q' then
        hread(l, a); hread(l, b); ri <= a; rq <= b;
        wait until rising_edge(clk);
        t_start <= cycles;
      else
        hread(l, w);
        loop
          s := s xor shift_left(s, 13); s := s xor shift_right(s, 17); s := s xor shift_left(s, 5);
          exit when to_integer(s(15 downto 0)) mod 100 >= GAP_PCT;
          iv <= '0';
          wait until rising_edge(clk);
        end loop;
        iv <= '1'; hi <= w;
        loop
          wait until rising_edge(clk);
          exit when rdy = '1';
        end loop;
        if tag = 'X' then n := n + 1; end if;
        nres <= n;
      end if;
    end loop;
    iv <= '0';
    wait until rising_edge(clk);
    loop
      wait until rising_edge(clk);
      exit when idle = '1';
    end loop;
    t_end <= cycles;
    for j in 0 to 4 loop wait until rising_edge(clk); end loop;
    eof <= true;
    wait;
  end process p_in;

  p_chk : process
    file f : text;
    variable st : file_open_status;
    variable l : line;
    variable tag : character;
    variable w : std_logic_vector(31 downto 0);
    variable tg, fl : integer;
    variable v : std_logic_vector(127 downto 0);
    variable m : std_logic_vector(15 downto 0);
    variable errors, results : natural := 0;
  begin
    file_open(st, f, VECTORS, read_mode);
    loop
      wait until rising_edge(clk);
      if wbv = '1' then
        tag := 'N';
        while tag /= 'X' and not endfile(f) loop
          readline(f, l);
          if l'length > 0 then read(l, tag); end if;
        end loop;
        if tag /= 'X' then
          errors := errors + 1;
          report "write-back without an expected result" severity error;
        else
          hread(l, w); read(l, tg); hread(l, v); hread(l, m); read(l, fl);
          results := results + 1;
          if NEG and results = 1 then v(0) := not v(0); end if;
          if to_integer(unsigned(wbr)) /= tg or wbd /= v or wbm /= m or (wbf = '1') /= (fl = 1) then
            errors := errors + 1;
            if errors <= 10 then
              report "result " & integer'image(results) & " (word " & to_hstring(w) & "): dut " &
                integer'image(to_integer(unsigned(wbr))) & " " & to_hstring(wbd) & " " & to_hstring(wbm) & " " &
                std_logic'image(wbf) & ", expected " & integer'image(tg) & " " & to_hstring(v) & " " &
                to_hstring(m) & " " & integer'image(fl) severity error;
            end if;
          end if;
        end if;
      end if;
      if eof then
        if results /= nres then
          errors := errors + 1;
          report "results " & integer'image(results) & ", expected " & integer'image(nres) severity error;
        end if;
        report "vu_upper_tb: " & integer'image(results) & " results in " & integer'image(t_end - t_start) &
          " clocks, " & integer'image(errors) & " errors";
        if errors = 0 then report "vu_upper_tb PASS"; else report "vu_upper_tb FAIL" severity failure; end if;
        finish;
      end if;
    end loop;
  end process p_chk;
end architecture sim;
