-------------------------------------------------------------------------------
-- Title      : Testbench of vu_efu with the vectors of vu_efu_vectors.cpp
-- File       : vu_efu_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-10
-------------------------------------------------------------------------------
-- Description:
-- Gives each T line to vu_efu (GAP clocks between the words) and compares o_p with the
-- expected P value. Checks: the values, o_done before a time limit for each word.
-- Reports the words, the errors and the largest number of clocks of each index.
-- NEG = true changes bit 0 of the first expected value (negative control).
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use std.env.all;

entity vu_efu_tb is
  generic (
    VECTORS : string := "vu_efu.txt";
    GAP     : natural := 1;
    ITER    : positive := 1;           -- digit steps of the root and of the reciprocal in each clock (K251)
    NEG     : boolean := false
  );
end entity vu_efu_tb;

architecture sim of vu_efu_tb is
  signal clk : std_logic := '0';
  signal rst : std_logic := '1';
  signal start, busy, done : std_logic := '0';
  signal op  : std_logic_vector(6 downto 0) := (others => '0');
  signal v   : std_logic_vector(127 downto 0) := (others => '0');
  signal fsf : std_logic_vector(1 downto 0) := "00";
  signal p   : std_logic_vector(31 downto 0);
begin
  clk <= not clk after 5 ns;

  dut : entity work.vu_efu
    generic map (ITER => ITER)
    port map (clk => clk, rst => rst, i_start => start, i_op => op, i_v => v, i_fsf => fsf,
              o_busy => busy, o_done => done, o_p => p);

  p_main : process
    file fin : text;
    variable l : line;
    variable c : character;
    variable i_op : std_logic_vector(7 downto 0);
    variable i_f : integer;
    variable i_v : std_logic_vector(127 downto 0);
    variable i_p : std_logic_vector(31 downto 0);
    variable n, errs, clocks : natural := 0;
    type mx_t is array (16#70# to 16#7F#) of natural;
    variable mx : mx_t := (others => 0);
  begin
    file_open(fin, VECTORS, read_mode);
    wait until rising_edge(clk); wait until rising_edge(clk);
    rst <= '0';
    while not endfile(fin) loop
      readline(fin, l);
      if l'length = 0 then next; end if;
      read(l, c);
      if c /= 'T' then next; end if;
      hread(l, i_op); read(l, i_f); hread(l, i_v); hread(l, i_p);
      if NEG and n = 0 then i_p(0) := not i_p(0); end if;
      op <= i_op(6 downto 0); fsf <= std_logic_vector(to_unsigned(i_f, 2)); v <= i_v;
      start <= '1';
      wait until rising_edge(clk);
      start <= '0';
      clocks := 1;
      while done /= '1' loop
        wait until rising_edge(clk);
        clocks := clocks + 1;
        assert clocks < 500 report "vu_efu: no o_done" severity failure;
      end loop;
      if clocks > mx(to_integer(unsigned(i_op))) then mx(to_integer(unsigned(i_op))) := clocks; end if;
      if p /= i_p then
        errs := errs + 1;
        if errs <= 20 then
          report "word " & integer'image(n) & " index " & to_hstring(i_op) & " fsf " & integer'image(i_f) &
                 " v " & to_hstring(i_v) & ": dut " & to_hstring(p) & " expected " & to_hstring(i_p) severity error;
        end if;
      end if;
      n := n + 1;
      for k in 1 to GAP loop wait until rising_edge(clk); end loop;
    end loop;
    for k in mx'range loop
      if mx(k) > 0 then report "index " & to_hstring(to_unsigned(k, 8)) & ": " & integer'image(mx(k)) & " clocks"; end if;
    end loop;
    if errs = 0 and n > 0 then
      report "PASS vu_efu: " & integer'image(n) & " words, 0 errors";
      finish;
    else
      report "FAIL vu_efu: " & integer'image(n) & " words, " & integer'image(errs) & " errors" severity failure;
    end if;
    wait;
  end process;
end architecture sim;
